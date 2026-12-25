; Taking the metadata out of a picture without decoding it: EXIF (and so GPS),
; XMP, IPTC and comments, from JPEG, PNG, WebP, GIF, TIFF, AVIF, HEIC and
; JPEG XL files. What shows the picture stays: the colour profile and the
; orientation, which is written back as an EXIF block that holds nothing else.
;
; strip_job(in, len) is a media job. It sets STRIP_CHANGED in the flags when it
; left something out, and STRIP_GPS when that included GPS tags.

%include "macros.inc"
%include "media.inc"

%define STRIP_CHANGED 1
%define STRIP_GPS     2

extern m_fail, m_alloc, m_sniff, out_put, out_byte, out_be16, out_be32
extern out_le32, out_pos, out_flags, out_addr, crc32_update

section .rodata
exif_header:    db "Exif", 0, 0
xmp_header:     db "http://ns.adobe.com/xap/1.0/", 0
xmp_ext_header: db "http://ns.adobe.com/xmp/extension/", 0
icc_header:     db "ICC_PROFILE", 0
; a TIFF block with one tag, the orientation, whose value goes at byte 19
tiff_minimal:   db "MM", 0, 42, 0,0,0,8, 0,1, 1,0x12, 0,3, 0,0,0,1, 0,1, 0,0, 0,0,0,0
%define TIFF_MINIMAL_LEN 26
; the same without any tag
tiff_empty:     db 0,0,0,0, "MM", 0, 42, 0,0,0,8, 0,0, 0,0,0,0
%define TIFF_EMPTY_LEN 18
xmp_uuid:       db 0xbe,0x7a,0xcf,0xcb,0x97,0xa9,0x42,0xe8,0x9c,0x71,0x99,0x94,0x91,0xe3,0xaf,0xac

section .data
; tags that say something about the picture's making: TIFF's directory
drop_tags:  dw 270, 271, 272, 305, 306, 315, 316, 700, 33432, 33723, 34377
            dw 0x8769, 0x8825, 0x927c, 0x9c9b, 0x9c9c, 0x9c9d, 0x9c9e, 0x9c9f, 0xa420, 0
type_size:  db 0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4

section .bss align=16
in_ptr:     resq 1
in_len:     resq 1
tiff_be:    resq 1              ; 1: the TIFF block being read is big-endian
chunk_tmp:  resb 64
; TIFF
t_base:     resq 1              ; the block, in the output
t_len:      resq 1
t_budget:   resq 1              ; directories still to visit
; HEIF
%define ITEMS_MAX 128
item_count: resq 1
item_ids:   resd ITEMS_MAX
item_kinds: resb ITEMS_MAX      ; 1 EXIF, 2 XML
idat_pos:   resq 1
idat_len:   resq 1
ext_count:  resq 1
%define EXTENTS_MAX 64
ext_pos:    resq EXTENTS_MAX
ext_len:    resq EXTENTS_MAX

section .text

; rd16(rax = address) -> eax; rd32 likewise. In the byte order of tiff_be.
rd16:
    movzx eax, word [rax]
    cmp byte [tiff_be], 0
    je .out
    rol ax, 8
.out:
    ret
rd32:
    mov eax, [rax]
    cmp byte [tiff_be], 0
    je .out
    bswap eax
.out:
    ret

; tiff_order(rdi = block) -> ZF clear when it is not TIFF
tiff_order:
    cmp word [rdi], 'II'
    je .le
    cmp word [rdi], 'MM'
    je .be
    or eax, 1
    ret
.le:
    mov byte [tiff_be], 0
    xor eax, eax
    ret
.be:
    mov byte [tiff_be], 1
    xor eax, eax
    ret

; exif_scan(rdi = TIFF block, rsi = len) -> eax = its orientation (1 when it
; names none); sets STRIP_GPS in the flags when it has a GPS directory
exif_scan:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r15d, 1
    cmp rsi, 8
    jb .out
    call tiff_order
    jnz .out
    lea rax, [r12 + 4]
    call rd32
    mov ebx, eax                    ; the first directory
    lea rcx, [rbx + 2]
    cmp rcx, r13
    ja .out
    lea rax, [r12 + rbx]
    call rd16
    mov r14d, eax                   ; its entries
    add rbx, 2
.entry:
    test r14d, r14d
    jz .out
    lea rcx, [rbx + 12]
    cmp rcx, r13
    ja .out
    lea rax, [r12 + rbx]
    call rd16
    cmp eax, 0x112
    jne .not_orientation
    lea rax, [r12 + rbx + 8]
    call rd16
    lea ecx, [rax - 1]
    cmp ecx, 8
    jae .next
    mov r15d, eax
    jmp .next
.not_orientation:
    cmp eax, 0x8825
    jne .next
    or qword [out_flags], STRIP_GPS
.next:
    add rbx, 12
    dec r14d
    jmp .entry
.out:
    mov eax, r15d
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; put_tiff_minimal(dil = orientation): the block that keeps only that
put_tiff_minimal:
    push rbx
    mov ebx, edi
    lea rdi, [tiff_minimal]
    mov esi, TIFF_MINIMAL_LEN
    call out_put
    mov rdi, [out_pos]
    sub rdi, TIFF_MINIMAL_LEN - 19
    call out_addr
    mov [rax], bl
    pop rbx
    ret

; put_rest(pos): the input from pos on, as it is
put_rest:
    mov rsi, [in_len]
    sub rsi, rdi
    jbe .out
    add rdi, [in_ptr]
    jmp out_put
.out:
    ret

; strip_job(in, len)
FUNC strip_job
    push rbx
    mov [in_ptr], rdi
    mov [in_len], rsi
    call m_sniff
    cmp eax, FMT_JPEG
    je .jpeg
    cmp eax, FMT_PNG
    je .png
    cmp eax, FMT_WEBP
    je .webp
    cmp eax, FMT_GIF
    je .gif
    cmp eax, FMT_TIFF
    je .tiff
    cmp eax, FMT_JXL
    je .jxl
    cmp eax, FMT_AVIF
    je .heif
    cmp eax, FMT_HEIC
    je .heif
    jmp .out                        ; nothing this knows how to hold metadata
.jpeg:
    call strip_jpeg
    jmp .out
.png:
    call strip_png
    jmp .out
.webp:
    call strip_webp
    jmp .out
.gif:
    call strip_gif
    jmp .out
.tiff:
    call strip_tiff
    jmp .out
.jxl:
    call strip_jxl
    jmp .out
.heif:
    call strip_heif
.out:
    pop rbx
    ret

; ------------------------------------------------------------------- JPEG ---
strip_jpeg:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [in_ptr]
    mov r13, [in_len]
    mov rdi, r12
    mov esi, 2
    call out_put
    mov ebx, 2                      ; position
.segment:
    lea rax, [rbx + 2]
    cmp rax, r13
    ja .rest
    cmp byte [r12 + rbx], 0xff
    jne m_fail
.fill:
    lea rax, [rbx + 2]
    cmp rax, r13
    ja .rest
    cmp byte [r12 + rbx + 1], 0xff
    jne .marker
    inc rbx
    jmp .fill
.marker:
    movzx r14d, byte [r12 + rbx + 1]
    cmp r14d, 0xd9                  ; end of image: what follows is not it
    je .end
    cmp r14d, 0x01
    je .bare
    lea eax, [r14 - 0xd0]
    cmp eax, 8
    jae .with_length
.bare:
    lea rdi, [r12 + rbx]
    mov esi, 2
    call out_put
    add rbx, 2
    jmp .segment
.with_length:
    lea rax, [rbx + 4]
    cmp rax, r13
    ja .rest
    movzx r15d, word [r12 + rbx + 2]
    rol r15w, 8                     ; length, counting its own two bytes
    cmp r15d, 2
    jb m_fail
    lea rax, [rbx + r15 + 2]
    cmp rax, r13
    ja .rest

    cmp r14d, 0xe0                  ; APP0: JFIF stays, its thumbnail does not
    je .app0
    cmp r14d, 0xe1
    je .app1
    cmp r14d, 0xe2
    je .app2
    cmp r14d, 0xee                  ; Adobe: says how the colours are coded
    je .keep
    lea eax, [r14 - 0xe3]
    cmp eax, 0xef - 0xe3 + 1
    jb .drop                        ; other applications, Photoshop's IPTC
    cmp r14d, 0xfe                  ; a comment
    je .drop
.keep:
    lea rdi, [r12 + rbx]
    lea rsi, [r15 + 2]
    call out_put
    add rbx, r15
    add rbx, 2
    cmp r14d, 0xda
    jne .segment
    ; the entropy-coded data of a scan: up to the next marker
    mov rcx, rbx
.scan:
    lea rax, [rcx + 2]
    cmp rax, r13
    ja .scan_to_end
    cmp byte [r12 + rcx], 0xff
    jne .scan_next
    mov al, [r12 + rcx + 1]
    test al, al
    jz .scan_next
    cmp al, 0xff
    je .scan_next
    sub al, 0xd0
    cmp al, 8
    jae .scan_end
.scan_next:
    inc rcx
    jmp .scan
.scan_to_end:
    mov rcx, r13
.scan_end:
    lea rdi, [r12 + rbx]
    mov rsi, rcx
    sub rsi, rbx
    call out_put
    mov rbx, rcx
    jmp .segment

.app0:
    cmp r15d, 7
    jb .keep
    cmp dword [r12 + rbx + 4], 'JFXX'
    je .drop
    jmp .keep
.app1:
    cmp r15d, 8
    jb .drop
    cmp dword [r12 + rbx + 4], 'Exif'
    jne .drop                       ; XMP, or something nobody else reads
    cmp word [r12 + rbx + 8], 0
    jne .drop
    lea rdi, [r12 + rbx + 10]
    lea rsi, [r15 - 8]
    call exif_scan
    cmp eax, 1
    je .drop
    mov r14d, eax
    mov edi, 0xffe1
    call out_be16
    mov edi, 2 + 6 + TIFF_MINIMAL_LEN
    call out_be16
    lea rdi, [exif_header]
    mov esi, 6
    call out_put
    mov edi, r14d
    call put_tiff_minimal
    ; an EXIF block that was already no more than this changes nothing
    cmp r15d, 2 + 6 + TIFF_MINIMAL_LEN
    jne .drop
    mov rdi, [out_pos]
    sub rdi, 4 + 6 + TIFF_MINIMAL_LEN
    call out_addr
    mov rdi, rax
    lea rsi, [r12 + rbx]
    mov ecx, 4 + 6 + TIFF_MINIMAL_LEN
    repe cmpsb
    jne .drop
    add rbx, r15
    add rbx, 2
    jmp .segment
.app2:
    cmp r15d, 14
    jb .drop
    lea rsi, [r12 + rbx + 4]
    lea rdi, [icc_header]
    mov ecx, 12
    repe cmpsb
    je .keep
.drop:                              ; MPF and the like
    or qword [out_flags], STRIP_CHANGED
    add rbx, r15
    add rbx, 2
    jmp .segment

.end:
    lea rdi, [r12 + rbx]
    mov esi, 2
    call out_put
    add rbx, 2
    cmp rbx, r13
    jae .out
    or qword [out_flags], STRIP_CHANGED
    jmp .out
.rest:                              ; cut off: nothing more to find in it
    mov rdi, rbx
    call put_rest
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; -------------------------------------------------------------------- PNG ---
strip_png:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [in_ptr]
    mov r13, [in_len]
    mov rdi, r12
    mov esi, 8
    call out_put
    mov ebx, 8
.chunk:
    lea rax, [rbx + 12]
    cmp rax, r13
    ja .rest
    mov r14d, [r12 + rbx]
    bswap r14d                      ; data length
    lea rax, [rbx + r14 + 12]
    cmp rax, r13
    ja .rest
    mov r15d, [r12 + rbx + 4]       ; type
    cmp r15d, 'eXIf'
    je .exif
    cmp r15d, 'tEXt'
    je .drop
    cmp r15d, 'zTXt'
    je .drop
    cmp r15d, 'iTXt'
    je .drop
    cmp r15d, 'tIME'
    je .drop
    lea rdi, [r12 + rbx]
    lea rsi, [r14 + 12]
    call out_put
    lea rbx, [rbx + r14 + 12]
    cmp r15d, 'IEND'
    jne .chunk
    cmp rbx, r13
    jae .out
    or qword [out_flags], STRIP_CHANGED
    jmp .out
.exif:
    lea rdi, [r12 + rbx + 8]
    mov rsi, r14
    call exif_scan
    cmp eax, 1
    je .drop
    ; the new chunk: type and data first, for the checksum
    mov dword [chunk_tmp], 'eXIf'
    lea rsi, [tiff_minimal]
    lea rdi, [chunk_tmp + 4]
    mov ecx, TIFF_MINIMAL_LEN
    rep movsb
    mov [chunk_tmp + 4 + 19], al
    cmp r14d, TIFF_MINIMAL_LEN      ; already no more than this
    jne .changed_exif
    lea rsi, [r12 + rbx + 8]
    lea rdi, [chunk_tmp + 4]
    mov ecx, TIFF_MINIMAL_LEN
    repe cmpsb
    je .same_exif
.changed_exif:
    or qword [out_flags], STRIP_CHANGED
.same_exif:
    mov edi, TIFF_MINIMAL_LEN
    call out_be32
    lea rdi, [chunk_tmp]
    mov esi, 4 + TIFF_MINIMAL_LEN
    call out_put
    xor edi, edi
    lea rsi, [chunk_tmp]
    mov edx, 4 + TIFF_MINIMAL_LEN
    call crc32_update
    mov edi, eax
    call out_be32
    lea rbx, [rbx + r14 + 12]
    jmp .chunk
.drop:
    or qword [out_flags], STRIP_CHANGED
    lea rbx, [rbx + r14 + 12]
    jmp .chunk
.rest:
    mov rdi, rbx
    call put_rest
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- WebP ---
strip_webp:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, [in_ptr]
    mov r13, [in_len]
    mov eax, [r12 + 4]
    add rax, 8
    cmp rax, r13
    cmovb r13, rax                  ; what follows the RIFF chunk is dropped
    cmp rax, [in_len]
    jae .sized
    or qword [out_flags], STRIP_CHANGED
.sized:
    mov rdi, r12
    mov esi, 12
    call out_put
    mov ebx, 12
    mov qword [rsp], 0              ; where VP8X's flags are in the output
    xor ebp, ebp                    ; 1: an EXIF chunk was written
.chunk:
    lea rax, [rbx + 8]
    cmp rax, r13
    ja .done
    mov r15d, [r12 + rbx]           ; type
    mov r14d, [r12 + rbx + 4]       ; length
    mov rax, r14
    and eax, 1
    lea r14, [r14 + rax]            ; with its padding
    lea rax, [rbx + r14 + 8]
    cmp rax, r13
    jbe .whole
    mov r14, r13
    sub r14, rbx
    sub r14, 8                      ; cut off: copy what there is
.whole:
    cmp r15d, 'XMP '
    je .drop
    cmp r15d, 'EXIF'
    je .exif
    cmp r15d, 'VP8X'
    jne .copy
    cmp r14, 1
    jb .copy
    mov rax, [out_pos]
    add rax, 8
    mov [rsp], rax
.copy:
    lea rdi, [r12 + rbx]
    lea rsi, [r14 + 8]
    call out_put
    lea rbx, [rbx + r14 + 8]
    jmp .chunk
.exif:
    lea rdi, [r12 + rbx + 8]
    mov esi, [r12 + rbx + 4]
    cmp rsi, r14
    cmova rsi, r14
    cmp rsi, 6
    jb .scan
    cmp dword [rdi], 'Exif'         ; some writers keep JPEG's prefix
    jne .scan
    add rdi, 6
    sub rsi, 6
.scan:
    call exif_scan
    cmp eax, 1
    je .drop
    mov r15d, eax
    mov ebp, 1
    cmp r14, TIFF_MINIMAL_LEN
    jne .changed
    lea rsi, [r12 + rbx + 8]
    lea rdi, [tiff_minimal]
    mov ecx, 19
    repe cmpsb
    je .write
.changed:
    or qword [out_flags], STRIP_CHANGED
.write:
    lea rdi, [r12 + rbx]            ; the fourcc
    mov esi, 4
    call out_put
    mov edi, TIFF_MINIMAL_LEN
    call out_le32
    mov edi, r15d
    call put_tiff_minimal
    lea rbx, [rbx + r14 + 8]
    jmp .chunk
.drop:
    or qword [out_flags], STRIP_CHANGED
    lea rbx, [rbx + r14 + 8]
    jmp .chunk
.done:
    mov rdi, [rsp]
    test rdi, rdi
    jz .size
    call out_addr
    and byte [rax], ~0x0c           ; no EXIF, no XMP
    test ebp, ebp
    jz .size
    or byte [rax], 0x08
.size:
    mov edi, 4
    call out_addr
    mov rcx, [out_pos]
    sub rcx, 8
    mov [rax], ecx
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; -------------------------------------------------------------------- GIF ---
; skip_blocks(rbx = position): past a chain of sub-blocks; rbx = r13 when it
; runs off the end
skip_blocks:
.next:
    cmp rbx, r13
    jae .end
    movzx eax, byte [r12 + rbx]
    inc rbx
    test eax, eax
    jz .out
    add rbx, rax
    jmp .next
.end:
    mov rbx, r13
.out:
    ret

strip_gif:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [in_ptr]
    mov r13, [in_len]
    cmp r13, 13
    jb m_fail
    mov ebx, 13
    movzx eax, byte [r12 + 10]
    test al, 0x80
    jz .screen
    and eax, 7
    mov ecx, eax
    mov eax, 6
    shl eax, cl                     ; 3 * 2^(n+1)
    add ebx, eax
.screen:
    cmp rbx, r13
    ja m_fail
    mov rdi, r12
    mov rsi, rbx
    call out_put
.block:
    cmp rbx, r13
    jae .out
    mov r14, rbx                    ; where this block starts
    mov al, [r12 + rbx]
    cmp al, 0x3b
    je .trailer
    cmp al, 0x21
    je .extension
    cmp al, 0x2c
    jne .rest
    ; an image: descriptor, colour table, code size, data
    lea rax, [rbx + 10]
    cmp rax, r13
    ja .rest
    movzx eax, byte [r12 + rbx + 9]
    add rbx, 10
    test al, 0x80
    jz .data
    and eax, 7
    mov ecx, eax
    mov eax, 6
    shl eax, cl
    add rbx, rax
.data:
    inc rbx
    call skip_blocks
    jmp .keep
.extension:
    lea rax, [rbx + 2]
    cmp rax, r13
    ja .rest
    movzx r15d, byte [r12 + rbx + 1]
    add rbx, 2
    cmp r15d, 0xfe
    je .drop
    cmp r15d, 0xff
    jne .other
    lea rax, [rbx + 12]
    cmp rax, r13
    ja .other
    cmp byte [r12 + rbx], 11
    jne .other
    cmp dword [r12 + rbx + 1], 'XMP '
    jne .other
    cmp dword [r12 + rbx + 5], 'Data'
    je .drop
.other:
    call skip_blocks
.keep:
    mov rax, rbx
    cmp rax, r13
    cmova rax, r13
    mov rsi, rax
    sub rsi, r14
    lea rdi, [r12 + r14]
    call out_put
    jmp .block
.drop:
    or qword [out_flags], STRIP_CHANGED
    call skip_blocks
    jmp .block
.trailer:
    mov edi, 0x3b
    call out_byte
    inc rbx
    cmp rbx, r13
    jae .out
    or qword [out_flags], STRIP_CHANGED
    jmp .out
.rest:
    mov rdi, rbx
    call put_rest
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- TIFF ---
; The file keeps its layout: entries are taken out of the directories and what
; they pointed at is zeroed.

; zero_value(rdi = entry offset): the data an entry keeps elsewhere.
; rsi, rdx = the directory, which it may not reach into
zero_value:
    push rbx
    push r12
    mov r12, rdi
    mov rax, [t_base]
    lea rax, [rax + r12 + 2]
    call rd16
    cmp eax, 13
    ja .out
    movzx ebx, byte [type_size + rax]
    mov rax, [t_base]
    lea rax, [rax + r12 + 4]
    call rd32
    imul rbx, rax                   ; bytes
    cmp rbx, 4
    jbe .out
    mov rax, [t_base]
    lea rax, [rax + r12 + 8]
    call rd32
    cmp eax, 8
    jb .out
    lea rcx, [rax + rbx]
    cmp rcx, [t_len]
    ja .out
    cmp rax, rdx
    jae .clear
    cmp rcx, rsi
    ja .out                         ; it overlaps the directory
.clear:
    mov rdi, [t_base]
    add rdi, rax
    mov rcx, rbx
    xor eax, eax
    rep stosb
.out:
    pop r12
    pop rbx
    ret

; is_pointer(eax = tag) -> ZF set: the entry points at a directory of metadata
is_pointer:
    cmp eax, 0x8769
    je .out
    cmp eax, 0x8825
    je .out
    cmp eax, 0xa005
.out:
    ret

; erase_ifd(rdi = offset, esi = depth): a directory of metadata, all of it
erase_ifd:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13d, esi
    dec qword [t_budget]
    js .out
    cmp r12, 8
    jb .out
    lea rax, [r12 + 2]
    cmp rax, [t_len]
    ja .out
    mov rax, [t_base]
    add rax, r12
    call rd16
    mov r14d, eax                   ; entries
    imul eax, eax, 12
    lea r15, [r12 + rax + 2]        ; end of the directory
    cmp r15, [t_len]
    ja .out
    lea rbx, [r12 + 2]
.entry:
    cmp rbx, r15
    jae .cleared
    mov rax, [t_base]
    add rax, rbx
    call rd16
    call is_pointer
    jne .value
    cmp r13d, 4
    jae .value
    mov rax, [t_base]
    lea rax, [rax + rbx + 8]
    call rd32
    mov edi, eax
    lea esi, [r13 + 1]
    call erase_ifd
.value:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r15
    call zero_value
    add rbx, 12
    jmp .entry
.cleared:
    mov rdi, [t_base]
    add rdi, r12
    mov rcx, r15
    sub rcx, r12
    xor eax, eax
    rep stosb                       ; a count of nothing, and zeros
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; clean_ifd(rdi = offset, esi = depth) -> rax = the next directory's offset
clean_ifd:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov ebp, esi
    xor eax, eax
    mov [rsp], rax                  ; the result
    dec qword [t_budget]
    js .out
    cmp r12, 8
    jb .out
    lea rax, [r12 + 2]
    cmp rax, [t_len]
    ja m_fail
    mov rax, [t_base]
    add rax, r12
    call rd16
    mov r14d, eax                   ; entries
    imul eax, eax, 12
    lea r15, [r12 + rax + 2]        ; end of the entries
    lea rax, [r15 + 4]
    cmp rax, [t_len]
    ja m_fail
    mov rax, [t_base]
    add rax, r15
    call rd32
    mov [rsp], rax
    lea rbx, [r12 + 2]              ; reading
    lea r13, [r12 + 2]              ; writing
.entry:
    cmp rbx, r15
    jae .entries_done
    mov rax, [t_base]
    add rax, rbx
    call rd16
    lea rcx, [drop_tags]
.find:
    movzx edx, word [rcx]
    test edx, edx
    jz .kept
    cmp edx, eax
    je .drop
    add rcx, 2
    jmp .find
.drop:
    or qword [out_flags], STRIP_CHANGED
    cmp eax, 0x8825
    jne .not_gps
    or qword [out_flags], STRIP_GPS
.not_gps:
    call is_pointer
    jne .drop_value
    mov rax, [t_base]
    lea rax, [rax + rbx + 8]
    call rd32
    mov edi, eax
    mov esi, 1
    call erase_ifd
.drop_value:
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [r15 + 4]
    call zero_value
    add rbx, 12
    jmp .entry
.kept:
    cmp eax, 330                    ; SubIFDs: one offset, or an array of them
    jne .move
    cmp ebp, 3
    jae .move
    mov rax, [t_base]
    lea rax, [rax + rbx + 4]
    call rd32
    cmp eax, 1
    jne .move                       ; rare enough to leave as they are
    mov rax, [t_base]
    lea rax, [rax + rbx + 8]
    call rd32
    mov edi, eax
    lea esi, [rbp + 1]
    call clean_ifd
.move:
    mov rax, [t_base]
    lea rsi, [rax + rbx]
    lea rdi, [rax + r13]
    mov ecx, 12
    rep movsb
    add rbx, 12
    add r13, 12
    jmp .entry
.entries_done:
    cmp r13, r15
    je .out                         ; nothing was taken out
    mov rax, [t_base]
    lea rcx, [r13 - 2]
    sub rcx, r12
    mov eax, ecx
    xor edx, edx
    mov ecx, 12
    div ecx                         ; the new count
    mov rcx, [t_base]
    cmp byte [tiff_be], 0
    je .count
    rol ax, 8
.count:
    mov [rcx + r12], ax
    mov rax, [rsp]                  ; the link to the next directory moves up
    cmp byte [tiff_be], 0
    je .link
    bswap eax
.link:
    mov [rcx + r13], eax
    lea rdi, [rcx + r13 + 4]
    mov rcx, r15
    sub rcx, r13                    ; (r15 + 4) - (r13 + 4)
    xor eax, eax
    rep stosb
.out:
    mov rax, [rsp]
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

strip_tiff:
    push rbx
    mov rdi, [in_ptr]
    mov rsi, [in_len]
    call out_put
    xor edi, edi
    call out_addr
    mov [t_base], rax
    mov rax, [in_len]
    mov [t_len], rax
    mov rdi, [t_base]
    call tiff_order
    jnz m_fail
    mov qword [t_budget], 256
    mov rax, [t_base]
    add rax, 4
    call rd32
    mov ebx, eax
.directory:
    test ebx, ebx
    jz .out
    cmp qword [t_budget], 0
    jle .out
    mov edi, ebx
    xor esi, esi
    call clean_ifd
    mov rbx, rax
    jmp .directory
.out:
    pop rbx
    ret

; ------------------------------------------------------------------ boxes ---
; ISO base media: size, type, contents.

; box_at(rdi = position, rsi = end) -> eax = type, rdx = contents, rcx = end of
; the box. Fails on a box that does not fit.
box_at:
    mov r8, [in_ptr]
    lea rax, [rdi + 8]
    cmp rax, rsi
    ja m_fail
    mov ecx, [r8 + rdi]
    bswap ecx
    mov rdx, rax
    cmp ecx, 1
    jne .sized
    lea rax, [rdi + 16]
    cmp rax, rsi
    ja m_fail
    mov rcx, [r8 + rdi + 8]
    bswap rcx
    mov rdx, rax
    jmp .check
.sized:
    test ecx, ecx
    jnz .check
    mov rcx, rsi
    sub rcx, rdi                    ; 0: to the end
.check:
    mov rax, rsi
    sub rax, rdi
    cmp rcx, rax
    ja m_fail
    add rcx, rdi
    cmp rcx, rdx
    jb m_fail
    mov eax, [r8 + rdi + 4]
    ret

; ---------------------------------------------------------------- JPEG XL ---
strip_jxl:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, [in_ptr]
    mov r13, [in_len]
    cmp word [r12], 0x0aff
    jne .container
    mov rdi, r12                    ; a bare codestream carries none
    mov rsi, r13
    call out_put
    jmp .out
.container:
    xor ebx, ebx
.box:
    cmp rbx, r13
    jae .out
    mov rdi, rbx
    mov rsi, r13
    call box_at
    mov r14, rdx                    ; contents
    mov r15, rcx                    ; end
    cmp eax, 'Exif'
    je .exif
    cmp eax, 'xml '
    je .drop
    cmp eax, 'jumb'
    je .drop
    cmp eax, 'brob'                 ; a compressed box: what is in it?
    jne .keep
    lea rax, [r14 + 4]
    cmp rax, r15
    ja .keep
    mov eax, [r12 + r14]
    cmp eax, 'Exif'
    je .drop
    cmp eax, 'xml '
    je .drop
    cmp eax, 'jumb'
    je .drop
.keep:
    lea rdi, [r12 + rbx]
    mov rsi, r15
    sub rsi, rbx
    call out_put
    mov rbx, r15
    jmp .box
.exif:
    ; four bytes say where in the box the TIFF block starts
    lea rax, [r14 + 4]
    cmp rax, r15
    ja .drop
    mov eax, [r12 + r14]
    bswap eax
    lea rdi, [r14 + rax + 4]
    cmp rdi, r15
    jae .drop
    mov rsi, r15
    sub rsi, rdi
    add rdi, r12
    call exif_scan
.drop:
    or qword [out_flags], STRIP_CHANGED
    mov rbx, r15
    jmp .box
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------ AVIF and HEIC ---
; The metadata are items of the file, found through the item tables. They are
; overwritten where they are, so that no offset moves.

strip_heif:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rdi, [in_ptr]
    mov rsi, [in_len]
    call out_put
    mov qword [item_count], 0
    mov qword [idat_pos], 0
    mov qword [idat_len], 0
    xor ebx, ebx
.top:
    lea rax, [rbx + 8]
    cmp rax, [in_len]
    ja .out
    mov rdi, rbx
    mov rsi, [in_len]
    call box_at
    mov r14, rdx
    mov r15, rcx
    cmp eax, 'meta'
    je .meta
    cmp eax, 'uuid'
    jne .next_top
    lea rax, [r14 + 16]
    cmp rax, r15
    ja .next_top
    mov rsi, [in_ptr]
    add rsi, r14
    lea rdi, [xmp_uuid]
    mov ecx, 16
    repe cmpsb
    jne .next_top
    mov rdi, r14                    ; an XMP box of its own
    add rdi, 16
    call out_addr
    mov rdi, rax
    mov rcx, r15
    sub rcx, r14
    sub rcx, 16
    mov al, ' '
    rep stosb
    or qword [out_flags], STRIP_CHANGED
    jmp .next_top
.meta:
    ; a full box: four bytes of version and flags, then the tables
    lea r12, [r14 + 4]
    mov r13, r15
    ; the item list and the data box first, the locations after
.find_info:
    lea rax, [r12 + 8]
    cmp rax, r13
    ja .find_places
    mov rdi, r12
    mov rsi, r13
    call box_at
    cmp eax, 'iinf'
    jne .not_info
    mov rdi, rdx
    mov rsi, rcx
    push rcx
    push rcx
    call read_items
    pop rcx
    pop rcx
    jmp .info_next
.not_info:
    cmp eax, 'idat'
    jne .info_next
    mov [idat_pos], rdx
    mov rax, rcx
    sub rax, rdx
    mov [idat_len], rax
.info_next:
    mov r12, rcx
    jmp .find_info
.find_places:
    cmp qword [item_count], 0
    je .next_top
    lea r12, [r14 + 4]
.places:
    lea rax, [r12 + 8]
    cmp rax, r13
    ja .next_top
    mov rdi, r12
    mov rsi, r13
    call box_at
    mov r12, rcx
    cmp eax, 'iloc'
    jne .places
    mov rdi, rdx
    mov rsi, rcx
    call read_places
    jmp .places
.next_top:
    mov rbx, r15
    jmp .top
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; read_items(rdi = contents of iinf, rsi = its end): which items are metadata
read_items:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r8, [in_ptr]
    lea rax, [r12 + 6]
    cmp rax, r13
    ja m_fail
    cmp byte [r8 + r12], 0
    je .count16
    add r12, 8
    jmp .entry
.count16:
    add r12, 6
.entry:
    lea rax, [r12 + 8]
    cmp rax, r13
    ja .out
    mov rdi, r12
    mov rsi, r13
    call box_at
    mov r14, rdx
    mov r15, rcx
    cmp eax, 'infe'
    jne .next
    mov r8, [in_ptr]
    lea rax, [r14 + 4]
    cmp rax, r15
    ja .next
    movzx eax, byte [r8 + r14]      ; version
    cmp eax, 2
    je .v2
    cmp eax, 3
    jne .next
    lea rax, [r14 + 14]
    cmp rax, r15
    ja .next
    mov ebx, [r8 + r14 + 4]
    bswap ebx
    lea r14, [r14 + 10]             ; to the type
    jmp .type
.v2:
    lea rax, [r14 + 12]
    cmp rax, r15
    ja .next
    movzx ebx, word [r8 + r14 + 4]
    rol bx, 8
    lea r14, [r14 + 8]
.type:
    mov eax, [r8 + r14]
    mov ecx, 1
    cmp eax, 'Exif'
    je .add
    cmp eax, 'mime'
    jne .next
    ; a name, then the content type: both NUL-terminated
    add r14, 4
.name:
    cmp r14, r15
    jae .next
    cmp byte [r8 + r14], 0
    je .named
    inc r14
    jmp .name
.named:
    inc r14
    ; does the content type mention xml?
.search:
    lea rax, [r14 + 3]
    cmp rax, r15
    ja .next
    cmp byte [r8 + r14], 0
    je .next
    cmp word [r8 + r14], 'xm'
    jne .step
    cmp byte [r8 + r14 + 2], 'l'
    je .xml
.step:
    inc r14
    jmp .search
.xml:
    mov ecx, 2
.add:
    mov rax, [item_count]
    cmp rax, ITEMS_MAX
    jae .next
    mov [item_ids + rax * 4], ebx
    mov [item_kinds + rax], cl
    inc qword [item_count]
.next:
    mov r12, r15
    jmp .entry
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; take(rbx = position, r13 = end, ecx = bytes: 0, 2, 4 or 8) -> rax = the number
take:
    xor eax, eax
    test ecx, ecx
    jz .out
    mov rdx, r13
    sub rdx, rbx
    cmp rcx, rdx
    ja m_fail
    mov rdx, [in_ptr]
    add rdx, rbx
    add rbx, rcx
.byte:
    shl rax, 8
    movzx r8d, byte [rdx]
    or rax, r8
    inc rdx
    dec ecx
    jnz .byte
.out:
    ret

; read_places(rdi = contents of iloc, rsi = its end): find the metadata items'
; bytes and overwrite them
read_places:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 56
    mov rbx, rdi
    mov r13, rsi
    mov ecx, 1
    call take
    mov [rsp], rax                  ; version
    cmp eax, 2
    ja m_fail
    mov ecx, 3
    call take
    mov ecx, 1
    call take
    mov rcx, rax
    shr rax, 4
    mov [rsp + 8], rax              ; offset size
    and rcx, 15
    mov [rsp + 16], rcx             ; length size
    mov ecx, 1
    call take
    mov rcx, rax
    shr rax, 4
    mov [rsp + 24], rax             ; base offset size
    and rcx, 15
    cmp qword [rsp], 0
    jne .has_index
    xor ecx, ecx
.has_index:
    mov [rsp + 32], rcx             ; index size
    mov ecx, 2
    cmp qword [rsp], 2
    jb .count
    mov ecx, 4
.count:
    call take
    mov r14, rax                    ; items
.item:
    test r14, r14
    jz .out
    dec r14
    mov ecx, 2
    cmp qword [rsp], 2
    jb .id
    mov ecx, 4
.id:
    call take
    mov r15, rax                    ; id
    xor ebp, ebp                    ; construction method
    cmp qword [rsp], 0
    je .reference
    mov ecx, 2
    call take
    and eax, 15
    mov ebp, eax
.reference:
    mov ecx, 2
    call take
    mov rcx, [rsp + 24]
    call take
    mov [rsp + 40], rax             ; base
    mov ecx, 2
    call take
    mov r12, rax                    ; extents
    mov qword [ext_count], 0
.extent:
    test r12, r12
    jz .extents_done
    dec r12
    mov rcx, [rsp + 32]
    call take
    mov rcx, [rsp + 8]
    call take
    add rax, [rsp + 40]
    mov [rsp + 48], rax             ; offset
    mov rcx, [rsp + 16]
    call take                       ; length
    cmp ebp, 1
    ja .extent                      ; data kept in another item
    mov rdx, [in_len]
    test ebp, ebp
    jz .in_file
    mov rdx, [idat_len]
.in_file:
    mov rcx, [rsp + 48]
    cmp rcx, rdx
    ja .extent
    mov r8, rdx
    sub r8, rcx
    cmp rax, r8
    ja .extent
    test ebp, ebp
    jz .placed
    add rcx, [idat_pos]
.placed:
    mov r8, [ext_count]
    cmp r8, EXTENTS_MAX
    jae .extent
    mov [ext_pos + r8 * 8], rcx
    mov [ext_len + r8 * 8], rax
    inc qword [ext_count]
    jmp .extent
.extents_done:
    xor ecx, ecx
.match:
    cmp rcx, [item_count]
    jae .item
    cmp [item_ids + rcx * 4], r15d
    je .matched
    inc rcx
    jmp .match
.matched:
    movzx edi, byte [item_kinds + rcx]
    call overwrite_item
    jmp .item
.out:
    add rsp, 56
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; overwrite_item(edi = kind): the extents in ext_pos and ext_len
overwrite_item:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15d, edi
    cmp qword [ext_count], 0
    je .out
    or qword [out_flags], STRIP_CHANGED
    cmp r15d, 1
    jne .write

    ; EXIF: put it together to look for a GPS directory
    xor r12d, r12d                  ; bytes
    xor ecx, ecx
.sum:
    cmp rcx, [ext_count]
    jae .summed
    add r12, [ext_len + rcx * 8]
    inc rcx
    jmp .sum
.summed:
    cmp r12, [in_len]
    ja .write
    mov rdi, r12
    call m_alloc
    mov r13, rax
    mov rdi, rax
    xor ecx, ecx
.gather:
    cmp rcx, [ext_count]
    jae .gathered
    mov rsi, [in_ptr]
    add rsi, [ext_pos + rcx * 8]
    mov rdx, [ext_len + rcx * 8]
    push rcx
    mov rcx, rdx
    rep movsb
    pop rcx
    inc rcx
    jmp .gather
.gathered:
    cmp r12, 4
    jb .write
    mov eax, [r13]
    bswap eax
    add rax, 4
    cmp rax, r12
    jae .write
    lea rdi, [r13 + rax]
    mov rsi, r12
    sub rsi, rax
    call exif_scan
.write:
    xor r12d, r12d                  ; position within the item
    xor ebx, ebx                    ; extent
.extent:
    cmp rbx, [ext_count]
    jae .out
    mov rdi, [ext_pos + rbx * 8]
    call out_addr
    mov r13, rax
    mov r14, [ext_len + rbx * 8]
    xor ecx, ecx
.byte:
    cmp rcx, r14
    jae .next
    mov al, ' '                     ; XML
    cmp r15d, 1
    jne .store
    xor eax, eax
    cmp r12, TIFF_EMPTY_LEN
    jae .store
    lea rdx, [tiff_empty]
    mov al, [rdx + r12]
.store:
    mov [r13 + rcx], al
    inc rcx
    inc r12
    jmp .byte
.next:
    inc rbx
    jmp .extent
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
