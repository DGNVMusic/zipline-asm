; What an upload does to its pictures: taking the metadata out (src/lib/gps)
; and compressing them (src/lib/compress.ts). Both work on the temporary file.

%include "macros.inc"
%include "media.inc"

extern media_run, media_release, media_out, media_out_len, media_flags
extern strip_job, ffmpeg_run, convert_job, convert_handles, m_sniff
extern ralloc, mem_copy, fmt_u64, make_cuid, write_all, st_temp_dir

%define STAT_SIZE_OFF 48

section .rodata
LSTR temp_prefix, "/zmedia-"
a_ffmpeg:   db "ffmpeg", 0
a_nostdin:  db "-nostdin", 0
a_loglevel: db "-loglevel", 0
a_error:    db "error", 0
a_threads:  db "-threads", 0
a_one:      db "1", 0
a_maxpix:   db "-max_pixels", 0
a_pixels:   db "67108864", 0
a_i:        db "-i", 0
a_y:        db "-y", 0
a_frames:   db "-frames:v", 0
a_update:   db "-update", 0
a_codec:    db "-c:v", 0
a_mjpeg:    db "mjpeg", 0
a_pixfmt:   db "-pix_fmt", 0
a_yuvj:     db "yuvj420p", 0
a_q:        db "-q:v", 0
a_quality:  db "-quality", 0
a_libjxl:   db "libjxl", 0
a_distance: db "-distance", 0
ext_jpg:    db "jpg", 0
ext_png:    db "png", 0
ext_webp:   db "webp", 0
ext_jxl:    db "jxl", 0

section .bss align=16
statbuf:    resb 144
argv:       resq 32
number:     resb 32

section .text

; map_file(path) -> rax = the file's bytes | 0, rdx = their number. unmap_file
; gives them back.
map_file:
    push rbx
    push r12
    push r13
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .none
    mov rbx, rax
    mov rdi, rax
    lea rsi, [statbuf]
    SYSCALL SYS_fstat
    test rax, rax
    js .close_none
    mov r12, [statbuf + STAT_SIZE_OFF]
    test r12, r12
    jz .close_none
    xor edi, edi
    mov rsi, r12
    mov edx, PROT_READ
    mov r10d, MAP_PRIVATE
    mov r8, rbx
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja .close_none
    mov r13, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r13
    mov rdx, r12
    jmp .out
.close_none:
    mov rdi, rbx
    SYSCALL SYS_close
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; write_file(path, ptr, len) -> 0 | -errno, replacing what was there
write_file:
    push rbx
    push r12
    push r13
    mov r12, rsi
    mov r13, rdx
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    mov r10d, 0o600
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call write_all
    mov r12, rax
    mov rdi, rbx
    SYSCALL SYS_close
    mov rax, r12
.out:
    pop r13
    pop r12
    pop rbx
    ret

; extension(fmt) -> rax = its C string
FUNC image_extension
    lea rax, [ext_jpg]
    cmp edi, FMT_PNG
    jne .webp
    lea rax, [ext_png]
.webp:
    cmp edi, FMT_WEBP
    jne .jxl
    lea rax, [ext_webp]
.jxl:
    cmp edi, FMT_JXL
    jne .out
    lea rax, [ext_jxl]
.out:
    ret

; temp_path(fmt) -> rax = a new C path in the temporary directory, ending in the
; format's extension
FUNC image_temp_path
    push rbx
    push r12
    push r13
    mov r13d, edi
    mov rdi, [st_temp_dir + 8]
    add rdi, 64
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [st_temp_dir]
    mov rdx, [st_temp_dir + 8]
    call mem_copy
    mov rdi, rax
    lea rsi, [temp_prefix]
    mov edx, temp_prefix_len
    call mem_copy
    mov r12, rax
    mov rdi, rax
    call make_cuid
    add r12, 24
    mov byte [r12], '.'
    inc r12
    mov edi, r13d
    call image_extension
.copy:
    mov cl, [rax]
    mov [r12], cl
    inc rax
    inc r12
    test cl, cl
    jnz .copy
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

; image_strip(path) -> eax = 0 done, 1 done and GPS tags were among what went,
; -1 the file could not be read through; rdx = its new size, or -1 unchanged
FUNC image_strip
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r14, -1                     ; the size
    xor r15d, r15d                  ; the result
    call map_file
    test rax, rax
    jz .out                         ; nothing in it
    mov r12, rax
    mov r13, rdx
    lea rdi, [strip_job]
    mov rsi, rax
    mov rdx, r13
    xor ecx, ecx
    xor r8d, r8d
    call media_run
    mov rdi, r12
    mov rsi, r13
    push rax
    push rax
    SYSCALL SYS_munmap
    pop rax
    pop rax
    test eax, eax
    jnz .failed
    test qword [media_flags], 1
    jz .release
    mov rdi, rbx
    mov rsi, [media_out]
    mov rdx, [media_out_len]
    call write_file
    test rax, rax
    jnz .release_failed
    mov r14, [media_out_len]
    mov rax, [media_flags]
    shr eax, 1
    and eax, 1
    mov r15d, eax
.release:
    call media_release
    jmp .out
.release_failed:
    call media_release
.failed:
    mov r15d, -1
.out:
    mov eax, r15d
    mov rdx, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro ARG 1
    mov qword [r15], %1
    add r15, 8
%endmacro
%macro ARG_OF 1
    lea rax, [%1]
    ARG rax
%endmacro

; ffmpeg_convert(source, target, fmt, quality) -> eax = 1 | 0
ffmpeg_convert:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13d, edx
    mov r14d, ecx
    lea r15, [argv]
    ARG_OF a_ffmpeg
    ARG_OF a_nostdin
    ARG_OF a_loglevel
    ARG_OF a_error
    ARG_OF a_threads
    ARG_OF a_one
    ARG_OF a_maxpix
    ARG_OF a_pixels
    ARG_OF a_i
    ARG rbx
    cmp r13d, FMT_WEBP              ; which keeps an animation whole
    je .webp
    ARG_OF a_frames
    ARG_OF a_one
    ARG_OF a_update
    ARG_OF a_one
    cmp r13d, FMT_JPEG
    je .jpeg
    cmp r13d, FMT_JXL
    je .jxl
    jmp .output
.jpeg:
    ARG_OF a_codec
    ARG_OF a_mjpeg
    ARG_OF a_pixfmt
    ARG_OF a_yuvj
    ARG_OF a_q
    ; 100 -> 2 (best), 1 -> 31
    mov eax, 100
    sub eax, r14d
    imul eax, eax, 29
    xor edx, edx
    mov ecx, 99
    div ecx
    add eax, 2
    mov esi, eax
    lea rdi, [number]
    call fmt_u64
    mov byte [rax], 0
    ARG_OF number
    jmp .output
.jxl:
    ARG_OF a_codec
    ARG_OF a_libjxl
    ARG_OF a_distance
    ; libjxl's own scale: quality 90 is distance 1.0
    mov eax, 100
    sub eax, r14d
    xor edx, edx
    mov ecx, 10
    div ecx                         ; eax.edx
    lea rdi, [number]
    push rdx
    push rdx
    mov esi, eax
    call fmt_u64
    pop rdx
    pop rdx
    mov byte [rax], '.'
    add edx, '0'
    mov [rax + 1], dl
    mov byte [rax + 2], 0
    ARG_OF number
    jmp .output
.webp:
    ARG_OF a_quality
    mov esi, r14d
    lea rdi, [number]
    call fmt_u64
    mov byte [rax], 0
    ARG_OF number
.output:
    ARG_OF a_y
    ARG r12
    ARG 0
    lea rdi, [argv]
    call ffmpeg_run
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; image_compress(source, fmt, quality) -> rax = a new temporary file | 0 when
; the picture cannot be compressed, rdx = its size
FUNC image_compress
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi                    ; source
    mov r13d, esi                   ; format
    mov r14d, edx                   ; quality
    mov edi, r13d
    call image_temp_path
    mov r15, rax                    ; target

    ; our own codecs first
    mov rdi, rbx
    call map_file
    test rax, rax
    jz .failed
    mov r12, rax
    push rdx
    push rdx
    mov rdi, rax
    mov rsi, rdx
    call m_sniff
    mov edi, eax
    mov esi, r13d
    call convert_handles
    test eax, eax
    jz .foreign
    lea rdi, [convert_job]
    mov rsi, r12
    mov rdx, [rsp]
    mov ecx, r13d
    mov r8d, r14d
    call media_run
    mov r14d, eax
    mov rdi, r12
    mov rsi, [rsp]
    SYSCALL SYS_munmap
    add rsp, 16
    test r14d, r14d
    jnz .failed
    mov rdi, r15
    mov rsi, [media_out]
    mov rdx, [media_out_len]
    call write_file
    mov r14, [media_out_len]
    push rax
    push rax
    call media_release
    pop rax
    pop rax
    test rax, rax
    jnz .remove
    jmp .done
.foreign:
    mov rdi, r12
    mov rsi, [rsp]
    SYSCALL SYS_munmap
    add rsp, 16
    mov rdi, rbx
    mov rsi, r15
    mov edx, r13d
    mov ecx, r14d
    call ffmpeg_convert
    test eax, eax
    jz .remove
    mov rdi, r15
    call map_file
    test rax, rax
    jz .remove
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    SYSCALL SYS_munmap
.done:
    mov rax, r15
    mov rdx, r14
    jmp .out
.remove:
    mov edi, AT_FDCWD
    mov rsi, r15
    xor edx, edx
    SYSCALL SYS_unlinkat
.failed:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
