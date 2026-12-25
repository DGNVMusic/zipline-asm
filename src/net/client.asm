; HTTP/1.1 client, for http and https URLs. One connection per request.
;
; Streaming:  hc_new, hc_connect, hc_request, hc_write..., hc_response,
;             hc_header..., hc_read..., hc_free.
; Buffered:   http_fetch.
;
; Internal functions keep the client in rbx.

%include "macros.inc"
%include "structs.inc"
%include "net.inc"
%include "client.inc"

extern mem_copy, mem_eq, mem_eq_nocase, find_byte, parse_u64, fmt_u64
extern net_open, net_read, net_write, net_close, net_error, net_error_len

%define HOST_MAX   255
%define PATH_MAX_  8192
%define HEAD_MAX   32768
%define RBUF_MAX   32768
%define REQ_MAX    32768

%define BODY_NONE    0
%define BODY_LENGTH  1
%define BODY_CHUNKED 2
%define BODY_CLOSE   3

struc HC
    .net       resb NET_size
    .https     resq 1
    .port      resq 1
    .host_len  resq 1
    .path_len  resq 1
    .timeout   resq 1
    .status    resq 1
    .head_only resq 1               ; the request was HEAD
    .mode      resq 1               ; BODY_*
    .left      resq 1               ; of the body, or of the chunk
    .chunks    resq 1               ; chunks started
    .done      resq 1
    .rpos      resq 1
    .rlen      resq 1
    .head_len  resq 1
    .opt       resb TLSOPT_size
    .host      resb HOST_MAX + 1
    .path      resb PATH_MAX_
    .head      resb HEAD_MAX
    .rbuf      resb RBUF_MAX
    .req       resb REQ_MAX
endstruc

section .rodata
LSTR s_http, "http://"
LSTR s_https, "https://"
LSTR s_space_http, " HTTP/1.1", 13, 10, "Host: "
LSTR s_common, "Connection: close", 13, 10, "User-Agent: zipline", 13, 10
LSTR s_identity, "Accept-Encoding: identity", 13, 10
LSTR s_content_length, "Content-Length: "
LSTR h_content_length, "content-length"
LSTR h_transfer, "transfer-encoding"
LSTR h_location, "location"
LSTR h_content_type, "content-type"
LSTR s_chunked, "chunked"
LSTR m_head, "HEAD"
LSTR m_get, "GET"
alpn_http: db "http/1.1"
hex: db "0123456789ABCDEF"

%macro MESSAGE 2+
%1: db %2
%1_len equ $ - %1
%endmacro
MESSAGE e_url,      "the URL is not a valid http or https URL"
MESSAGE e_response, "the server sent an invalid HTTP response"
MESSAGE e_short,    "the server closed the connection before the response was complete"
MESSAGE e_large,    "the response is too large"
MESSAGE e_request,  "the request headers are too large"
MESSAGE e_memory,   "out of memory for an HTTP request"
MESSAGE e_redirect, "too many redirects"

section .text

%macro REASON 1
    lea rcx, [%1]
    mov [net_error], rcx
    mov qword [net_error_len], %1_len
%endmacro

; ---------------------------------------------------------------- the URL ----

; hc_url(rsi = url, rdx = length) -> 0 | -EINVAL: into .https, .host, .port, .path
; Credentials in the URL are refused, as fetch refuses them.
hc_url:
    push r12
    push r13
    push r14
    mov r12, rsi                            ; position
    lea r13, [rsi + rdx]                    ; end
    mov qword [rbx + HC.https], 0
    mov r14d, 80
    cmp rdx, s_https_len
    jb .plain
    mov rdi, r12
    mov esi, s_https_len
    lea rdx, [s_https]
    mov ecx, s_https_len
    call mem_eq_nocase
    test eax, eax
    jz .plain
    add r12, s_https_len
    mov qword [rbx + HC.https], 1
    mov r14d, 443
    jmp .authority
.plain:
    mov rax, r13
    sub rax, r12
    cmp rax, s_http_len
    jb .bad
    mov rdi, r12
    mov esi, s_http_len
    lea rdx, [s_http]
    mov ecx, s_http_len
    call mem_eq_nocase
    test eax, eax
    jz .bad
    add r12, s_http_len
.authority:
    xor ecx, ecx                            ; host length
.host:
    cmp r12, r13
    jae .host_end
    movzx eax, byte [r12]
    cmp al, ':'
    je .host_end
    cmp al, '/'
    je .host_end
    cmp al, '?'
    je .host_end
    cmp al, '#'
    je .host_end
    cmp al, '-'
    je .take
    cmp al, '.'
    je .take
    cmp al, '_'
    je .take
    mov edx, eax
    sub edx, '0'
    cmp edx, 9
    jbe .take
    mov edx, eax
    or edx, 32
    sub edx, 'a'
    cmp edx, 25
    ja .bad                                 ; including @ and [
.take:
    cmp rcx, HOST_MAX
    jae .bad
    mov [rbx + HC.host + rcx], al
    inc rcx
    inc r12
    jmp .host
.host_end:
    test rcx, rcx
    jz .bad
    mov [rbx + HC.host_len], rcx
    cmp r12, r13
    jae .port_done
    cmp byte [r12], ':'
    jne .port_done
    inc r12
    xor r14d, r14d
    xor ecx, ecx                            ; digits
.port:
    cmp r12, r13
    jae .port_end
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .port_end
    imul r14d, r14d, 10
    add r14d, eax
    cmp r14d, 65535
    ja .bad
    inc r12
    inc ecx
    jmp .port
.port_end:
    test ecx, ecx
    jnz .port_done
    mov r14d, 80                            ; "host:" means the default
    cmp qword [rbx + HC.https], 0
    je .port_done
    mov r14d, 443
.port_done:
    mov [rbx + HC.port], r14
    ; the path, with a leading slash, up to any fragment
    xor ecx, ecx
    cmp r12, r13
    jae .root
    cmp byte [r12], '/'
    je .path
    cmp byte [r12], '?'
    je .root
    cmp byte [r12], '#'
    jne .bad
.root:
    mov byte [rbx + HC.path], '/'
    mov ecx, 1
.path:
    cmp r12, r13
    jae .path_end
    movzx eax, byte [r12]
    inc r12
    cmp al, '#'
    je .path_end
    cmp rcx, PATH_MAX_ - 3
    ja .bad
    cmp al, ' '
    jbe .encode
    cmp al, 0x7f
    jae .encode
    mov [rbx + HC.path + rcx], al
    inc rcx
    jmp .path
.encode:
    mov byte [rbx + HC.path + rcx], '%'
    mov edx, eax
    shr edx, 4
    and eax, 15
    lea rdi, [hex]
    mov dl, [rdi + rdx]
    mov al, [rdi + rax]
    mov [rbx + HC.path + rcx + 1], dl
    mov [rbx + HC.path + rcx + 2], al
    add rcx, 3
    jmp .path
.path_end:
    mov [rbx + HC.path_len], rcx
    xor eax, eax
    jmp .out
.bad:
    REASON e_url
    mov rax, -EINVAL
.out:
    pop r14
    pop r13
    pop r12
    ret

; -------------------------------------------------------------- the request ----

; hc_new() -> the client | -errno
FUNC hc_new
    xor edi, edi
    mov esi, HC_size
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_PRIVATE | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    test rax, rax
    js .none
    mov qword [rax + HC.net + NET.fd], -1
    ret
.none:
    REASON e_memory
    ret

; hc_free(client)
FUNC hc_free
    push rbx
    mov rbx, rdi
    lea rdi, [rbx + HC.net]
    call net_close
    mov rdi, rbx
    mov esi, HC_size
    SYSCALL SYS_munmap
    pop rbx
    ret

; hc_connect(client, url, url length, timeout seconds) -> 0 | -errno
; Closes any connection the client still has.
FUNC hc_connect
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov [rbx + HC.timeout], rcx
    push rsi
    push rdx
    lea rdi, [rbx + HC.net]
    call net_close
    pop rdx
    pop rsi
    call hc_url
    test rax, rax
    js .out
    xor eax, eax
    mov [rbx + HC.status], rax
    mov [rbx + HC.rpos], rax
    mov [rbx + HC.rlen], rax
    mov [rbx + HC.head_len], rax
    mov [rbx + HC.done], rax
    xor ecx, ecx                            ; TLS options
    cmp qword [rbx + HC.https], 0
    je .open
    lea rax, [rbx + HC.host]
    mov [rbx + HC.opt + TLSOPT.name], rax
    mov rax, [rbx + HC.host_len]
    mov [rbx + HC.opt + TLSOPT.name_len], rax
    mov qword [rbx + HC.opt + TLSOPT.verify], TLS_VERIFY_FULL
    mov qword [rbx + HC.opt + TLSOPT.store], 0
    lea rax, [alpn_http]
    mov [rbx + HC.opt + TLSOPT.alpn], rax
    mov qword [rbx + HC.opt + TLSOPT.alpn_len], 8
    lea rcx, [rbx + HC.opt]
.open:
    lea rdi, [rbx + HC.net]
    mov rsi, [rbx + HC.port]
    mov rdx, [rbx + HC.timeout]
    lea r8, [rbx + HC.host]
    mov r9, [rbx + HC.host_len]
    call net_open
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; PIECE pointer, length: append to the request being built at r15
%macro PIECE 2
    mov rdi, r15
    mov rsi, %1
    mov rdx, %2
    call mem_copy
    mov r15, rax
%endmacro

; hc_request(client, method, method length, headers, headers length,
;            content length or -1 for none) -> 0 | -errno
; Sends the request head. A body of that length follows through hc_write.
FUNC hc_request
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 40
    mov rbx, rdi
    mov r12, rsi                            ; method
    mov r13, rdx
    mov r14, rcx                            ; headers
    mov rbp, r8
    mov [rsp + 32], r9                      ; content length

    lea rax, [rbp + HOST_MAX + 512]
    add rax, r13
    add rax, [rbx + HC.path_len]
    cmp rax, REQ_MAX
    ja .large
    mov rdi, r12
    mov rsi, r13
    lea rdx, [m_head]
    mov ecx, m_head_len
    call mem_eq
    mov [rbx + HC.head_only], rax

    lea r15, [rbx + HC.req]
    PIECE r12, r13
    mov byte [r15], ' '
    inc r15
    lea rax, [rbx + HC.path]
    PIECE rax, [rbx + HC.path_len]
    lea rax, [s_space_http]
    PIECE rax, s_space_http_len
    lea rax, [rbx + HC.host]
    PIECE rax, [rbx + HC.host_len]
    mov eax, 80
    cmp qword [rbx + HC.https], 0
    je .default
    mov eax, 443
.default:
    cmp rax, [rbx + HC.port]
    je .lines
    mov byte [r15], ':'
    lea rdi, [r15 + 1]
    mov rsi, [rbx + HC.port]
    call fmt_u64
    mov r15, rax
.lines:
    mov word [r15], 0x0a0d
    add r15, 2
    lea rax, [s_common]
    PIECE rax, s_common_len
    lea rax, [s_identity]
    PIECE rax, s_identity_len
    PIECE r14, rbp
    cmp qword [rsp + 32], -1
    je .end
    lea rax, [s_content_length]
    PIECE rax, s_content_length_len
    mov rdi, r15
    mov rsi, [rsp + 32]
    call fmt_u64
    mov word [rax], 0x0a0d
    lea r15, [rax + 2]
.end:
    mov word [r15], 0x0a0d
    add r15, 2
    lea rdi, [rbx + HC.net]
    lea rsi, [rbx + HC.req]
    mov rdx, r15
    sub rdx, rsi
    call net_write
    jmp .out
.large:
    REASON e_request
    mov rax, -E2BIG
.out:
    add rsp, 40
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; hc_write(client, data, length) -> 0 | -errno
FUNC hc_write
    jmp net_write                           ; .net is first

; ------------------------------------------------------------- the response ----

; fill() -> bytes added to .rbuf | 0 at the end | -errno. Only when it is empty.
fill:
    mov qword [rbx + HC.rpos], 0
    mov qword [rbx + HC.rlen], 0
    sub rsp, 8
    lea rdi, [rbx + HC.net]
    lea rsi, [rbx + HC.rbuf]
    mov edx, RBUF_MAX
    call net_read
    add rsp, 8
    test rax, rax
    js .out
    mov [rbx + HC.rlen], rax
.out:
    ret

; line(rdi = buffer, rsi = capacity) -> length without CRLF | -errno
line:
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d
.byte:
    mov rax, [rbx + HC.rpos]
    cmp rax, [rbx + HC.rlen]
    jb .have
    call fill
    test rax, rax
    js .out
    jz .short
    jmp .byte
.have:
    movzx ecx, byte [rbx + HC.rbuf + rax]
    inc qword [rbx + HC.rpos]
    cmp ecx, 10
    je .end
    cmp r14, r13
    jae .bad
    mov [r12 + r14], cl
    inc r14
    jmp .byte
.end:
    test r14, r14
    jz .done
    cmp byte [r12 + r14 - 1], 13
    jne .done
    dec r14
.done:
    mov rax, r14
    jmp .out
.short:
    REASON e_short
    mov rax, -ECONNRESET
    jmp .out
.bad:
    REASON e_response
    mov rax, -EPROTO
.out:
    pop r14
    pop r13
    pop r12
    ret

; read_head() -> status | -errno
; .head holds the status line and the headers, each ending in a newline.
read_head:
    push r12
    push r13
    sub rsp, 8
    xor r12d, r12d                          ; length
.line:
    mov rsi, HEAD_MAX - 1
    sub rsi, r12
    lea rdi, [rbx + HC.head + r12]
    call line
    test rax, rax
    js .out
    jz .end
    add r12, rax
    mov byte [rbx + HC.head + r12], 10
    inc r12
    cmp r12, HEAD_MAX - 2
    jae .bad
    jmp .line
.end:
    mov [rbx + HC.head_len], r12
    ; "HTTP/1.x NNN"
    cmp r12, 13
    jb .bad
    cmp dword [rbx + HC.head], "HTTP"
    jne .bad
    cmp dword [rbx + HC.head + 4], "/1.1"
    je .version
    cmp dword [rbx + HC.head + 4], "/1.0"
    jne .bad
.version:
    cmp byte [rbx + HC.head + 8], ' '
    jne .bad
    lea rdi, [rbx + HC.head + 9]
    mov esi, 3
    call parse_u64
    test rax, rax
    js .bad
    cmp rax, 100
    jb .bad
    jmp .out
.bad:
    REASON e_response
    mov rax, -EPROTO
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

; hc_header(client, lower-case name, length) -> rax = value (0 if none), rdx = length
FUNC hc_header
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    lea r14, [rbx + HC.head]                ; line start
    mov r15, r14
    add r15, [rbx + HC.head_len]            ; end
.line:
    cmp r14, r15
    jae .none
    mov rdi, r14
    mov rsi, r15
    sub rsi, r14
    mov edx, 10
    call find_byte
    test rax, rax
    js .none
    push rax                                ; line length
    push rax
    cmp rax, r13
    jbe .next
    cmp byte [r14 + r13], ':'
    jne .next
    mov rdi, r14
    mov rsi, r13
    mov rdx, r12
    mov rcx, r13
    call mem_eq_nocase
    test eax, eax
    jz .next
    pop rdx
    pop rdx
    lea rax, [r14 + r13 + 1]                ; value
    add rdx, r14                            ; its end
.leading:
    cmp rax, rdx
    jae .trimmed
    cmp byte [rax], ' '
    je .skip
    cmp byte [rax], 9
    jne .trailing
.skip:
    inc rax
    jmp .leading
.trailing:
    cmp byte [rdx - 1], ' '
    je .drop
    cmp byte [rdx - 1], 9
    jne .trimmed
.drop:
    dec rdx
    jmp .trailing
.trimmed:
    sub rdx, rax
    jmp .out
.next:
    pop rax
    pop rax
    lea r14, [r14 + rax + 1]
    jmp .line
.none:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; hc_response(client) -> status | -errno
; Reads the response head and works out how the body ends.
FUNC hc_response
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
.head:
    call read_head
    test rax, rax
    js .out
    cmp rax, 200
    jae .final
    cmp rax, 101
    jne .head                               ; 100 Continue and the like
    jmp .bad
.final:
    mov r12, rax
    mov [rbx + HC.status], rax
    mov qword [rbx + HC.left], 0
    mov qword [rbx + HC.chunks], 0
    mov qword [rbx + HC.done], 0
    mov qword [rbx + HC.mode], BODY_NONE
    cmp qword [rbx + HC.head_only], 0
    jne .ready
    cmp r12, 204
    je .ready
    cmp r12, 304
    je .ready
    mov rdi, rbx
    lea rsi, [h_transfer]
    mov edx, h_transfer_len
    call hc_header
    test rax, rax
    jz .length
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [s_chunked]
    mov ecx, s_chunked_len
    call mem_eq_nocase
    test eax, eax
    jz .bad                                 ; a coding we did not ask for
    mov qword [rbx + HC.mode], BODY_CHUNKED
    jmp .ready
.length:
    mov rdi, rbx
    lea rsi, [h_content_length]
    mov edx, h_content_length_len
    call hc_header
    test rax, rax
    jz .close
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .bad
    mov [rbx + HC.left], rax
    mov qword [rbx + HC.mode], BODY_LENGTH
    jmp .ready
.close:
    mov qword [rbx + HC.mode], BODY_CLOSE
.ready:
    mov rax, r12
    jmp .out
.bad:
    REASON e_response
    mov rax, -EPROTO
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; next_chunk() -> 0 | -errno: sets .left, or .done after the last one
next_chunk:
    push r12
    sub rsp, 64
    cmp qword [rbx + HC.chunks], 0
    je .size
    mov rdi, rsp                            ; the CRLF after the previous data
    mov esi, 2
    call line
    test rax, rax
    js .out
    jnz .bad
.size:
    mov rdi, rsp
    mov esi, 64
    call line
    test rax, rax
    js .out
    xor ecx, ecx                            ; position
    xor edx, edx                            ; value
.digit:
    cmp rcx, rax
    jae .sized
    movzx esi, byte [rsp + rcx]
    mov edi, esi
    sub edi, '0'
    cmp edi, 9
    jbe .add
    or esi, 32
    mov edi, esi
    sub edi, 'a' - 10
    sub esi, 'a'
    cmp esi, 5
    ja .sized                               ; an extension, or junk
.add:
    mov r12, rdx
    shr r12, 56
    jnz .bad
    shl rdx, 4
    add rdx, rdi
    inc rcx
    jmp .digit
.sized:
    test rcx, rcx
    jz .bad
    cmp rcx, rax
    je .ok
    cmp byte [rsp + rcx], ';'
    jne .bad
.ok:
    inc qword [rbx + HC.chunks]
    mov [rbx + HC.left], rdx
    xor eax, eax
    test rdx, rdx
    jnz .out
.trailers:
    mov rdi, rsp
    mov esi, 64
    call line
    test rax, rax
    js .out
    jnz .trailers
    mov qword [rbx + HC.done], 1
    jmp .out
.bad:
    REASON e_response
    mov rax, -EPROTO
.out:
    add rsp, 64
    pop r12
    ret

; hc_read(client, buffer, length > 0) -> count | 0 at the end | -errno
FUNC hc_read
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
.again:
    xor eax, eax
    cmp qword [rbx + HC.done], 0
    jne .out
    cmp qword [rbx + HC.mode], BODY_NONE
    je .out
    cmp qword [rbx + HC.mode], BODY_CHUNKED
    jne .counted
    cmp qword [rbx + HC.left], 0
    jne .data
    call next_chunk
    test rax, rax
    js .out
    jmp .again
.counted:
    cmp qword [rbx + HC.mode], BODY_LENGTH
    jne .data
    cmp qword [rbx + HC.left], 0
    je .out
.data:
    mov rax, [rbx + HC.rpos]
    cmp rax, [rbx + HC.rlen]
    jb .buffered
    call fill
    test rax, rax
    js .out
    jnz .data
    cmp qword [rbx + HC.mode], BODY_CLOSE
    je .out
    REASON e_short
    mov rax, -ECONNRESET
    jmp .out
.buffered:
    mov rdx, [rbx + HC.rlen]
    sub rdx, [rbx + HC.rpos]
    cmp rdx, r13
    cmova rdx, r13
    cmp qword [rbx + HC.mode], BODY_CLOSE
    je .copy
    cmp rdx, [rbx + HC.left]
    cmova rdx, [rbx + HC.left]
    sub [rbx + HC.left], rdx
.copy:
    mov r13, rdx
    mov rdi, r12
    lea rsi, [rbx + HC.rbuf]
    add rsi, [rbx + HC.rpos]
    add [rbx + HC.rpos], rdx
    call mem_copy
    mov rax, r13
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ----------------------------------------------------------------- buffered ----


section .bss align=16
location: resb PATH_MAX_ + HOST_MAX + 32        ; where a redirect leads

section .text

; resolve_location(rsi = Location value, rdx = length) -> length in `location` | -errno
; Relative references are resolved against the URL just fetched.
resolve_location:
    push r12
    push r13
    push r15
    mov r12, rsi
    mov r13, rdx
    lea r15, [location]
    cmp r13, PATH_MAX_
    ja .bad
    ; absolute already?
    mov rdi, r12
    mov rsi, r13
    mov edx, ':'
    call find_byte
    test rax, rax
    js .relative
    mov rdi, r12
    mov rsi, rax                            ; before the colon
    mov edx, '/'
    call find_byte
    test rax, rax
    js .verbatim
.relative:
    cmp r13, 2
    jb .authority
    cmp word [r12], "//"
    jne .authority
    lea rax, [s_https]                      ; "//host/...": keep the scheme
    mov edx, 6
    cmp qword [rbx + HC.https], 0
    jne .scheme
    lea rax, [s_http]
    mov edx, 5
.scheme:
    PIECE rax, rdx
    jmp .verbatim
.authority:
    lea rax, [s_https]
    mov edx, s_https_len
    cmp qword [rbx + HC.https], 0
    jne .root
    lea rax, [s_http]
    mov edx, s_http_len
.root:
    PIECE rax, rdx
    lea rax, [rbx + HC.host]
    PIECE rax, [rbx + HC.host_len]
    mov byte [r15], ':'
    lea rdi, [r15 + 1]
    mov rsi, [rbx + HC.port]
    call fmt_u64
    mov r15, rax
    test r13, r13
    jz .verbatim
    cmp byte [r12], '/'
    je .verbatim
    ; relative to the directory of the current path
    mov rcx, [rbx + HC.path_len]
    xor edx, edx
.query:
    cmp rdx, rcx
    jae .slash
    cmp byte [rbx + HC.path + rdx], '?'
    je .slash
    inc rdx
    jmp .query
.slash:
    test rdx, rdx
    jz .directory
    cmp byte [rbx + HC.path + rdx - 1], '/'
    je .directory
    dec rdx
    jmp .slash
.directory:
    lea rax, [rbx + HC.path]
    PIECE rax, rdx
.verbatim:
    lea rax, [location]
    mov rcx, r15
    sub rcx, rax
    add rcx, r13
    cmp rcx, PATH_MAX_ + HOST_MAX + 32
    ja .bad
    PIECE r12, r13
    lea rax, [location]
    sub r15, rax
    mov rax, r15
    jmp .out
.bad:
    REASON e_url
    mov rax, -EINVAL
.out:
    pop r15
    pop r13
    pop r12
    ret

; http_fetch(FETCH) -> status | -errno
; Redirects are followed as fetch follows them: 303 (and 301 or 302 after a
; POST) become a GET without the body; the request headers are dropped when the
; redirect leaves the host.
FUNC http_fetch
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 88
    mov r12, rdi                            ; FETCH
    ; the parts that a redirect may change
    %define F_METHOD      [rsp]
    %define F_METHOD_LEN  [rsp + 8]
    %define F_URL         [rsp + 16]
    %define F_URL_LEN     [rsp + 24]
    %define F_BODY        [rsp + 32]
    %define F_HEADERS_LEN [rsp + 40]
    %define F_LEFT        [rsp + 48]
    mov rax, [r12 + FETCH.method]
    mov F_METHOD, rax
    mov rax, [r12 + FETCH.method_len]
    mov F_METHOD_LEN, rax
    mov rax, [r12 + FETCH.url]
    mov F_URL, rax
    mov rax, [r12 + FETCH.url_len]
    mov F_URL_LEN, rax
    mov rax, [r12 + FETCH.body]
    mov F_BODY, rax
    mov rax, [r12 + FETCH.headers_len]
    mov F_HEADERS_LEN, rax
    mov rax, [r12 + FETCH.redirects]
    mov F_LEFT, rax
    mov qword [r12 + FETCH.out_len], 0
    mov qword [r12 + FETCH.type_len], 0
    call hc_new
    test rax, rax
    js .out
    mov rbx, rax
.request:
    mov rdi, rbx
    mov rsi, F_URL
    mov rdx, F_URL_LEN
    mov rcx, [r12 + FETCH.timeout]
    call hc_connect
    test rax, rax
    js .done
    mov r9, -1
    cmp qword F_BODY, 0
    je .head
    mov r9, [r12 + FETCH.body_len]
.head:
    mov rdi, rbx
    mov rsi, F_METHOD
    mov rdx, F_METHOD_LEN
    mov rcx, [r12 + FETCH.headers]
    mov r8, F_HEADERS_LEN
    call hc_request
    test rax, rax
    js .done
    cmp qword F_BODY, 0
    je .response
    mov rdi, rbx
    mov rsi, F_BODY
    mov rdx, [r12 + FETCH.body_len]
    call hc_write
    ; a server may answer and close before it has read everything
.response:
    mov rdi, rbx
    call hc_response
    test rax, rax
    js .done
    mov r13, rax                            ; status
    cmp r13, 301
    je .redirect
    cmp r13, 302
    je .redirect
    cmp r13, 303
    je .redirect
    cmp r13, 307
    je .redirect
    cmp r13, 308
    jne .body
.redirect:
    cmp qword [r12 + FETCH.redirects], 0
    je .body                                ; the caller wants to see it
    mov rdi, rbx
    lea rsi, [h_location]
    mov edx, h_location_len
    call hc_header
    test rax, rax
    jz .body
    cmp qword F_LEFT, 0
    je .too_many
    dec qword F_LEFT
    ; remember the host before the URL is replaced
    mov r14, rax
    mov r15, rdx
    mov rbp, [rbx + HC.host_len]
    mov rax, [rbx + HC.port]
    mov [rsp + 56], rax
    mov rax, [rbx + HC.https]
    mov [rsp + 64], rax
    lea rdi, [rbx + HC.req]                 ; the old host, out of the way
    lea rsi, [rbx + HC.host]
    mov rdx, rbp
    call mem_copy
    mov rsi, r14
    mov rdx, r15
    call resolve_location
    test rax, rax
    js .done
    lea rcx, [location]
    mov F_URL, rcx
    mov F_URL_LEN, rax
    mov rsi, rcx
    mov rdx, rax
    call hc_url
    test rax, rax
    js .done
    ; another origin does not get our headers
    cmp [rbx + HC.host_len], rbp
    jne .elsewhere
    mov rax, [rbx + HC.port]
    cmp rax, [rsp + 56]
    jne .elsewhere
    mov rax, [rbx + HC.https]
    cmp rax, [rsp + 64]
    jne .elsewhere
    lea rdi, [rbx + HC.req]
    mov rsi, rbp
    lea rdx, [rbx + HC.host]
    mov rcx, rbp
    call mem_eq_nocase
    test eax, eax
    jnz .method
.elsewhere:
    mov qword F_HEADERS_LEN, 0
.method:
    cmp r13, 307
    jae .request
    cmp r13, 303
    je .get
    cmp qword F_BODY, 0
    je .request
.get:
    lea rax, [m_get]
    mov F_METHOD, rax
    mov qword F_METHOD_LEN, m_get_len
    mov qword F_BODY, 0
    jmp .request
.too_many:
    REASON e_redirect
    mov rax, -EPROTO
    jmp .done
.body:
    mov rdi, rbx
    lea rsi, [h_content_type]
    mov edx, h_content_type_len
    call hc_header
    test rax, rax
    jz .untyped
    cmp rdx, 120
    mov ecx, 120
    cmova rdx, rcx
    mov [r12 + FETCH.type_len], rdx
    lea rdi, [r12 + FETCH.type]
    mov rsi, rax
    call mem_copy
.untyped:
    xor r14d, r14d                          ; bytes so far
.read:
    mov rdx, [r12 + FETCH.out_cap]
    sub rdx, r14
    jz .full
    mov rsi, [r12 + FETCH.out]
    add rsi, r14
    mov rdi, rbx
    call hc_read
    test rax, rax
    js .done
    jz .complete
    add r14, rax
    jmp .read
.full:
    mov rdi, rbx                            ; is there anything more?
    mov rsi, rsp
    add rsi, 72
    mov edx, 1
    call hc_read
    test rax, rax
    js .done
    jz .complete
    REASON e_large
    mov rax, -E2BIG
    jmp .done
.complete:
    mov [r12 + FETCH.out_len], r14
    mov rax, r13
.done:
    mov r13, rax
    mov rdi, rbx
    call hc_free
    mov rax, r13
.out:
    add rsp, 88
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
