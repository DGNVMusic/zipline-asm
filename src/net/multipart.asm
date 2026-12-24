; Streaming multipart/form-data, behaving like @fastify/busboy upstream.
;
;   mp_open(content_type)        then
;   mp_data(-1, max)             to skip the preamble, then repeatedly
;   mp_next()                    1: a part's headers are read, 0: no more
;   mp_data(fd or -1, max)       its bytes, up to the next delimiter
;   mp_data(-2, max)             the same, into mp_sink (max bytes of room)

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern normalize_mime
extern body_read, write_all, mem_copy, mem_eq_nocase, mem_eq
extern ralloc, pct_decode, utf8_valid

%define BUF_SIZE     65536
%define HEADERS_MAX  16384
%define BOUNDARY_MAX 200

section .rodata
LSTR form_data_type, "multipart/form-data"
LSTR multipart_prefix, "multipart/"
LSTR k_boundary, "boundary"
LSTR h_disposition, "content-disposition"
LSTR h_type, "content-type"
LSTR v_form_data, "form-data"
LSTR k_name_param, "name"
LSTR k_filename, "filename"
LSTR k_filename_star, "filename*"
LSTR default_type, "text/plain"
LSTR octet_stream, "application/octet-stream"

section .bss align=16
global mp_filename, mp_type, mp_is_file, mp_name, mp_sink
mp_sink:     resq 1             ; where mp_data(-2, max) puts the bytes
mp_name:     resq 2             ; the field's name, pointer 0 when it has none
mp_filename: resq 2             ; pointer 0: the part has no filename
mp_type:     resq 2             ; the part's Content-Type value
mp_is_file:  resq 1
pos:         resq 1             ; unconsumed bytes are buf[pos .. end]
end:         resq 1
delim_len:   resq 1
delim:       resb BOUNDARY_MAX + 8      ; CR LF - - boundary
buf:         resb BUF_SIZE + 64

section .text

; next_param(r12 = cursor, r13 = end) -> 1 with rbx = key, rcx = key length,
;   r14 = value, r15 = value length (unquoted in place) | 0
next_param:
.skip:
    cmp r12, r13
    jae .none
    movzx eax, byte [r12]
    cmp al, ';'
    je .skip_one
    cmp al, ' '
    je .skip_one
    cmp al, 9
    jne .key
.skip_one:
    inc r12
    jmp .skip
.key:
    mov rbx, r12
.key_scan:
    cmp r12, r13
    jae .bare
    movzx eax, byte [r12]
    cmp al, '='
    je .value
    cmp al, ';'
    je .bare
    inc r12
    jmp .key_scan
.bare:                              ; a word without "="
    mov rcx, r12
    sub rcx, rbx
    mov r14, r12
    xor r15d, r15d
    jmp .found
.value:
    mov rcx, r12
    sub rcx, rbx
.key_trim:
    test rcx, rcx
    jz .key_trimmed
    cmp byte [rbx + rcx - 1], ' '
    ja .key_trimmed
    dec rcx
    jmp .key_trim
.key_trimmed:
    inc r12
.space:
    cmp r12, r13
    jae .empty
    cmp byte [r12], ' '
    jne .value_start
    inc r12
    jmp .space
.empty:
    mov r14, r12
    xor r15d, r15d
    jmp .found
.value_start:
    cmp byte [r12], '"'
    je .quoted
    mov r14, r12
.token:
    cmp r12, r13
    jae .token_done
    cmp byte [r12], ';'
    je .token_done
    inc r12
    jmp .token
.token_done:
    mov r15, r12
    sub r15, r14
.token_trim:
    test r15, r15
    jz .found
    cmp byte [r14 + r15 - 1], ' '
    ja .found
    dec r15
    jmp .token_trim
.quoted:
    inc r12
    mov r14, r12
    mov r15, r12                    ; write cursor
.quoted_next:
    cmp r12, r13
    jae .quoted_done
    movzx eax, byte [r12]
    inc r12
    cmp al, '"'
    je .quoted_done
    cmp al, '\'
    jne .store
    cmp r12, r13
    jae .store
    cmp byte [r12], '"'
    je .escaped
    cmp byte [r12], '\'
    jne .store
.escaped:
    movzx eax, byte [r12]
    inc r12
.store:
    mov [r15], al
    inc r15
    jmp .quoted_next
.quoted_done:
    sub r15, r14
.found:
    mov eax, 1
    ret
.none:
    xor eax, eax
    ret

; mp_open(content_type, len) -> 0 | -EPROTO (not multipart) | -EINVAL (no boundary)
FUNC mp_open
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    lea r13, [rdi + rsi]
    cmp rsi, multipart_prefix_len
    jb .not_multipart
    mov esi, multipart_prefix_len
    lea rdx, [multipart_prefix]
    mov ecx, multipart_prefix_len
    mov rdi, r12
    call mem_eq_nocase
    test eax, eax
    jz .not_multipart
    ; parameters follow the first ';'
.find:
    cmp r12, r13
    jae .no_boundary
    cmp byte [r12], ';'
    je .params
    inc r12
    jmp .find
.params:
    ; work on a copy: unquoting writes in place
    mov r14, r13
    sub r14, r12
    mov rdi, r14
    add rdi, 16
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r14
    call mem_copy
    mov r12, rbx
    lea r13, [rbx + r14]
.param:
    call next_param
    test eax, eax
    jz .no_boundary
    mov rdi, rbx
    mov rsi, rcx
    lea rdx, [k_boundary]
    mov ecx, k_boundary_len
    call mem_eq_nocase
    test eax, eax
    jz .param
    test r15, r15
    jz .no_boundary
    cmp r15, BOUNDARY_MAX
    ja .no_boundary
    mov dword [delim], 0x2d2d0a0d   ; CR LF - -
    lea rdi, [delim + 4]
    mov rsi, r14
    mov rdx, r15
    call mem_copy
    lea rax, [r15 + 4]
    mov [delim_len], rax
    mov word [buf], 0x0a0d          ; lets a leading delimiter match
    mov qword [pos], 0
    mov qword [end], 2
    xor eax, eax
    jmp .out
.not_multipart:
    mov rax, -EPROTO
    jmp .out
.no_boundary:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; fill() -> bytes added | 0 when the body has ended | -errno
fill:
    mov rax, [pos]
    test rax, rax
    jz .read
    mov rdx, [end]
    sub rdx, rax
    mov [end], rdx
    mov qword [pos], 0
    lea rdi, [buf]
    lea rsi, [buf + rax]
    sub rsp, 8
    call mem_copy
    add rsp, 8
.read:
    mov rsi, BUF_SIZE
    sub rsi, [end]
    jz .full
    lea rdi, [buf]
    add rdi, [end]
    sub rsp, 8
    call body_read
    add rsp, 8
    test rax, rax
    jle .out
    add [end], rax
.out:
    ret
.full:
    mov rax, -EINVAL
    ret

; search() -> rax = bytes from pos that precede a delimiter (or a possible
;   start of one), edx = 1 when the whole delimiter is there
search:
    mov r8, [pos]                   ; candidate
    mov r9, [end]
    mov r10, [delim_len]
    lea r11, [buf]
.scan:
    cmp r8, r9
    jae .none
    mov rax, r9
    sub rax, r8
    cmp rax, 16
    jb .byte
    movdqu xmm0, [r11 + r8]
    movdqa xmm1, [cr16]
    pcmpeqb xmm0, xmm1
    pmovmskb eax, xmm0
    test eax, eax
    jz .skip16
    bsf eax, eax
    add r8, rax
    jmp .candidate
.skip16:
    add r8, 16
    jmp .scan
.byte:
    cmp byte [r11 + r8], 13
    jne .next
.candidate:
    xor ecx, ecx
.compare:
    cmp rcx, r10
    jae .found
    lea rax, [r8 + rcx]
    cmp rax, r9
    jae .partial
    mov al, [r11 + rax]
    lea rdx, [delim]
    cmp al, [rdx + rcx]
    jne .next
    inc rcx
    jmp .compare
.next:
    inc r8
    jmp .scan
.found:
    mov rax, r8
    sub rax, [pos]
    mov edx, 1
    ret
.partial:
    mov rax, r8
    jmp .short
.none:
    mov rax, r9
.short:
    sub rax, [pos]
    xor edx, edx
    ret

section .rodata
align 16
cr16: times 16 db 13
section .text

; mp_data(fd, max) -> bytes before the next delimiter, which is consumed
;   | -E2BIG when more than max | -errno (-EINVAL: the body ended first)
; fd -1 discards.
FUNC mp_data
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; fd
    mov r13, rsi                    ; max
    xor r14d, r14d                  ; total
.scan:
    call search
    mov rbx, rax                    ; data bytes
    mov r15d, edx                   ; delimiter found
    add r14, rbx
    cmp r14, r13
    ja .too_big
    test rbx, rbx
    jz .consumed
    cmp r12, -2
    jne .to_fd
    mov rdi, [mp_sink]
    add rdi, r14
    sub rdi, rbx
    lea rsi, [buf]
    add rsi, [pos]
    mov rdx, rbx
    call mem_copy
    jmp .consumed
.to_fd:
    cmp r12, 0
    jl .consumed
    mov rdi, r12
    lea rsi, [buf]
    add rsi, [pos]
    mov rdx, rbx
    call write_all
    test rax, rax
    js .out
.consumed:
    add [pos], rbx
    test r15d, r15d
    jnz .delimiter
    call fill
    test rax, rax
    jg .scan
    js .out
    mov rax, -EINVAL
    jmp .out
.delimiter:
    mov rax, [delim_len]
    add [pos], rax
    mov rax, r14
    jmp .out
.too_big:
    mov rax, -E2BIG
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; need(n) -> 0 | -errno: have at least n bytes buffered
need:
    push rbx
    mov rbx, rdi
.more:
    mov rax, [end]
    sub rax, [pos]
    cmp rax, rbx
    jae .ok
    call fill
    test rax, rax
    jg .more
    js .out
    mov rax, -EINVAL
    jmp .out
.ok:
    xor eax, eax
.out:
    pop rbx
    ret

; to_utf8(ptr, len) -> rax = UTF-8, rdx = length: Latin-1 bytes are widened
to_utf8:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    call utf8_valid
    test eax, eax
    jz .widen
    mov rax, rbx
    mov rdx, r12
    jmp .out
.widen:
    lea rdi, [r12 + r12 + 16]
    call ralloc
    mov r13, rax
    xor ecx, ecx
    mov rdx, rax
.byte:
    cmp rcx, r12
    jae .done
    movzx eax, byte [rbx + rcx]
    inc rcx
    cmp al, 0x80
    jb .plain
    mov esi, eax
    shr esi, 6
    or esi, 0xc0
    mov [rdx], sil
    inc rdx
    and eax, 0x3f
    or eax, 0x80
.plain:
    mov [rdx], al
    inc rdx
    jmp .byte
.done:
    sub rdx, r13
    mov rax, r13
.out:
    pop r13
    pop r12
    pop rbx
    ret

; set_filename(ptr, len): keep the last path component, "." and ".." as empty
set_filename:
    push rbx
    push r12
    push r13
    call to_utf8
    mov rbx, rax
    mov r12, rdx
    mov rcx, r12
.back:
    test rcx, rcx
    jz .base
    movzx eax, byte [rbx + rcx - 1]
    cmp al, '/'
    je .base
    cmp al, '\'
    je .base
    dec rcx
    jmp .back
.base:
    add rbx, rcx
    sub r12, rcx
    cmp r12, 2
    ja .keep
    cmp r12, 0
    je .keep
    cmp byte [rbx], '.'
    jne .keep
    cmp r12, 1
    je .dots
    cmp byte [rbx + 1], '.'
    jne .keep
.dots:
    xor r12d, r12d
.keep:
    mov [mp_filename], rbx
    mov [mp_filename + 8], r12
    pop r13
    pop r12
    pop rbx
    ret

; disposition(value, end) -> 1 when it is form-data; records the filename
disposition:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov rsi, r13
    sub rsi, r12
    cmp rsi, v_form_data_len
    jb .no
    mov esi, v_form_data_len
    lea rdx, [v_form_data]
    mov ecx, v_form_data_len
    mov rdi, r12
    call mem_eq_nocase
    test eax, eax
    jz .no
    add r12, v_form_data_len
.param:
    call next_param
    test eax, eax
    jz .yes
    mov rdi, rbx
    mov rsi, rcx
    push rcx
    push rcx
    lea rdx, [k_name_param]
    mov ecx, k_name_param_len
    call mem_eq_nocase
    pop rcx
    pop rcx
    test eax, eax
    jz .filename
    mov [mp_name], r14
    mov [mp_name + 8], r15
    jmp .param
.filename:
    mov rdi, rbx
    mov rsi, rcx
    push rcx
    push rcx
    lea rdx, [k_filename]
    mov ecx, k_filename_len
    call mem_eq_nocase
    pop rcx
    pop rcx
    test eax, eax
    jz .star
    mov rdi, r14
    mov rsi, r15
    call set_filename
    jmp .param
.star:
    mov rdi, rbx
    mov rsi, rcx
    lea rdx, [k_filename_star]
    mov ecx, k_filename_star_len
    call mem_eq_nocase
    test eax, eax
    jz .param
    ; charset'language'percent-encoded
    xor ecx, ecx
.quote:
    cmp rcx, r15
    jae .param
    cmp byte [r14 + rcx], 39
    je .first
    inc rcx
    jmp .quote
.first:
    mov rbx, rcx                    ; charset length
    inc rcx
.quote2:
    cmp rcx, r15
    jae .param
    cmp byte [r14 + rcx], 39
    je .second
    inc rcx
    jmp .quote2
.second:
    inc rcx
    sub r15, rcx                    ; encoded length
    push rcx
    push rcx
    lea rdi, [r15 + 16]
    call ralloc
    pop rcx
    pop rsi
    lea rsi, [r14 + rcx]
    mov rdi, rax
    push rax
    push rax
    mov rdx, r15
    xor ecx, ecx
    call pct_decode                 ; also rejects what is not UTF-8
    pop rdi
    pop rdi
    test rax, rax
    js .param                       ; not UTF-8: keep what we had
    mov rsi, rax
    call set_filename
    jmp .param
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; mp_next() -> 1 (mp_filename, mp_type, mp_is_file set) | 0 at the closing
;   delimiter, with the rest of the body drained | -errno
FUNC mp_next
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [mp_filename], 0
    mov qword [mp_filename + 8], 0
    mov qword [mp_name], 0
    mov qword [mp_name + 8], 0
    lea rax, [default_type]
    mov [mp_type], rax
    mov qword [mp_type + 8], default_type_len

    mov edi, 2
    call need
    test rax, rax
    js .out
    mov rax, [pos]
    cmp word [buf + rax], 0x2d2d    ; "--": the end
    je .finish

    ; transport padding, then CRLF
.padding:
    mov edi, 2
    call need
    test rax, rax
    js .out
    mov rax, [pos]
    cmp byte [buf + rax], ' '
    je .pad_one
    cmp byte [buf + rax], 9
    je .pad_one
    cmp word [buf + rax], 0x0a0d
    jne .malformed
    jmp .headers                    ; pos stays on this CRLF
.pad_one:
    inc qword [pos]
    jmp .padding

    ; find the CRLF CRLF after the headers, starting at the delimiter's CRLF
.headers:
    mov r12d, 0                     ; offset from pos
.look:
    lea rdi, [r12 + 4]
    cmp rdi, HEADERS_MAX
    ja .malformed
    call need
    test rax, rax
    js .out
    mov rax, [pos]
    add rax, r12
    cmp dword [buf + rax], 0x0a0d0a0d
    je .have
    inc r12
    jmp .look
.have:
    lea rdi, [r12 + 16]
    call ralloc
    mov rbx, rax
    mov rdi, rax
    lea rsi, [buf]
    add rsi, [pos]
    lea rdx, [r12 + 2]              ; keeps the last line's CRLF
    call mem_copy
    lea rax, [r12 + 4]
    add [pos], rax

    lea r13, [rbx + r12 + 2]        ; end of the header block
    add rbx, 2                      ; past the delimiter's CRLF
    xor r14d, r14d                  ; saw a form-data disposition
.line:
    cmp rbx, r13
    jae .done
    mov r12, rbx                    ; end of line
.line_end:
    cmp word [r12], 0x0a0d
    je .line_found
    inc r12
    jmp .line_end
.line_found:
    mov rcx, rbx                    ; end of the name
.colon:
    cmp rcx, r12
    jae .next_line
    cmp byte [rcx], ':'
    je .named
    inc rcx
    jmp .colon
.named:
    lea r15, [rcx + 1]              ; value
.value_space:
    cmp r15, r12
    jae .value
    cmp byte [r15], ' '
    ja .value
    inc r15
    jmp .value_space
.value:
    mov rdi, rbx
    mov rsi, rcx
    sub rsi, rbx
    push rsi
    push rdi
    lea rdx, [h_disposition]
    mov ecx, h_disposition_len
    call mem_eq_nocase
    pop rdi
    pop rsi
    test eax, eax
    jz .type
    mov rdi, r15
    mov rsi, r12
    call disposition
    or r14d, eax
    jmp .next_line
.type:
    lea rdx, [h_type]
    mov ecx, h_type_len
    call mem_eq_nocase
    test eax, eax
    jz .next_line
    mov rdi, r15                    ; "type/subtype", or ignored
    mov rsi, r12
    sub rsi, r15
    call normalize_mime
    test rax, rax
    jz .next_line
    mov [mp_type], rax
    mov [mp_type + 8], rdx
.next_line:
    lea rbx, [r12 + 2]
    jmp .line
.done:
    ; a file has a filename or says it is a byte stream
    xor eax, eax
    test r14d, r14d
    jz .kind
    cmp qword [mp_filename], 0
    jne .is_file
    mov rdi, [mp_type]
    mov rsi, [mp_type + 8]
    lea rdx, [octet_stream]
    mov ecx, octet_stream_len
    call mem_eq_nocase
    test eax, eax
    jz .kind
    lea rax, [default_type]
    mov [mp_filename], rax
    mov qword [mp_filename + 8], 0
.is_file:
    mov eax, 1
.kind:
    mov [mp_is_file], rax
    mov eax, 1
    jmp .out
.finish:
    mov qword [pos], 0
    mov qword [end], 0
.drain:
    lea rdi, [buf]
    mov esi, BUF_SIZE
    call body_read
    test rax, rax
    jg .drain
    jmp .out                        ; 0, or a read error
.malformed:
    mov rax, -EINVAL
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
