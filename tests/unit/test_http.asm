; The parser is always fed input that ends exactly at an arena's guard page,
; so reading even one byte too far crashes the run.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "test.inc"

extern http_parse, mem_copy, arena_init

%define EDGE_BYTES 32768

section .bss align=8
edge:      resb ARENA_size
req:       resb REQ_size
rng:       resq 1
big:       resb 20000

section .text

; at_edge(src, len) -> http_parse result
at_edge:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    cmp qword [edge + ARENA.base], 0
    jne .ready
    lea rdi, [edge]
    mov esi, EDGE_BYTES
    call arena_init
.ready:
    mov rbx, [edge + ARENA.end]
    sub rbx, r13
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    mov rdi, rbx
    mov rsi, r13
    lea rdx, [req]
    call http_parse
    pop r13
    pop r12
    pop rbx
    ret

; CASE expected, "input"      (expected: 'ok' for "all of it consumed")
%define ok 1
%macro CASE 2
    TEXT rdi, rsi, %2
    push rsi
    call at_edge
    pop rcx
  %if %1 == 1
    CHECK_EQ rax, rcx
  %else
    CHECK_EQ rax, %1
  %endif
%endmacro

%macro FIELD 2
    CHECK_BYTES [req + REQ.%{1}_ptr], [req + REQ.%{1}_len], %2
%endmacro

%macro HEADER 3
    CHECK_BYTES [req + REQ.headers + %1 * HDR_size + HDR.name_ptr], [req + REQ.headers + %1 * HDR_size + HDR.name_len], %2
    CHECK_BYTES [req + REQ.headers + %1 * HDR_size + HDR.val_ptr], [req + REQ.headers + %1 * HDR_size + HDR.val_len], %3
%endmacro

FUNC test_http_valid
    CASE ok, `GET /a/b?x=1?y HTTP/1.1\r\nHost: h\r\nX-Pad: \t two words \t \r\nX-Empty:\r\n\r\n`
    FIELD method, "GET"
    FIELD target, "/a/b?x=1?y"
    CHECK_EQ qword [req + REQ.path_len], 4
    CHECK_EQ qword [req + REQ.minor], 1
    CHECK_EQ qword [req + REQ.keep_alive], 1
    CHECK_EQ qword [req + REQ.content_length], -1
    CHECK_EQ qword [req + REQ.header_count], 3
    HEADER 0, "Host", "h"
    HEADER 1, "X-Pad", "two words"
    HEADER 2, "X-Empty", ""

    CASE ok, `\r\n\r\nPOST /up HTTP/1.1\r\nhost: h\r\ncontent-length: 42\r\nConnection: Close\r\n\r\n`
    FIELD method, "POST"
    CHECK_EQ qword [req + REQ.content_length], 42
    CHECK_EQ qword [req + REQ.keep_alive], 0

    CASE ok, `GET / HTTP/1.0\r\n\r\n`
    CHECK_EQ qword [req + REQ.keep_alive], 0
    CASE ok, `GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n`
    CHECK_EQ qword [req + REQ.keep_alive], 1
    CASE ok, `GET / HTTP/1.1\r\nHost: h\r\nConnection:  upgrade ,\tclose, x\r\n\r\n`
    CHECK_EQ qword [req + REQ.keep_alive], 0
    CASE ok, `GET / HTTP/1.1\r\nHost: h\r\nConnection: ,,  \r\n\r\n`
    CHECK_EQ qword [req + REQ.keep_alive], 1
    CASE ok, `OPTIONS * HTTP/1.1\r\nHost: h\r\n\r\n`

    ; pipelined: only the first head is consumed
    TEXT rdi, rsi, `GET /1 HTTP/1.1\r\nHost: h\r\n\r\nGET /2 HTTP/1.1\r\n`
    call at_edge
    CHECK_EQ rax, 28
    ret

FUNC test_http_rejects
    CASE -400, `GET / HTTP/1.1\nHost: h\n\n`
    CASE -400, `\nGET / HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost : h\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\n folded\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\n: v\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nNoColon\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nX: a\rb\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nX: a\x00b\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nX: a\x7fb\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nContent-Length: -1\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nContent-Length: 1, 1\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nContent-Length:\r\n\r\n`
    CASE -400, `GET / HTTP/1.1\r\nHost: h\r\nContent-Length: 99999999999999999999\r\n\r\n`
    CASE -400, `GET  / HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET /a b HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET /\x80 HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET nope HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET *x HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `G(T / HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `ABCDEFGHIJKLMNOPQ / HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, ` / HTTP/1.1\r\nHost: h\r\n\r\n`
    CASE -400, `GET / \r\n\r\n`
    CASE -400, `GET /\r\n\r\n`
    CASE -400, `GET / HTTP/1.1 \r\nHost: h\r\n\r\n`
    CASE -400, `GET / http/1.1\r\nHost: h\r\n\r\n`
    CASE -505, `GET / HTTP/2.0\r\nHost: h\r\n\r\n`
    CASE -505, `GET / HTTP/1.2\r\nHost: h\r\n\r\n`
    CASE -501, `POST / HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n`
    ret

; fill_big(len): a request head of exactly len bytes, padded in one header
fill_big:
    push rbx
    mov rbx, rdi
    TEXT rsi, rdx, `GET / HTTP/1.1\r\nHost: h\r\nX: `
    lea rdi, [big]
    call mem_copy
    mov rdi, rax
    lea rcx, [big]
    add rcx, rbx
    sub rcx, 4
    sub rcx, rdi
    mov al, 'a'
    rep stosb
    mov dword [rdi], 0x0a0d0a0d
    pop rbx
    ret

%macro SIZED 2
    mov edi, %1
    call fill_big
    lea rdi, [big]
    mov esi, %1
    call at_edge
    CHECK_EQ rax, %2
%endmacro

FUNC test_http_limits
    SIZED HTTP_MAX_HEAD, HTTP_MAX_HEAD
    SIZED HTTP_MAX_HEAD + 1, -431

    ; unterminated and already full
    lea rdi, [big]
    mov al, 'a'
    mov ecx, HTTP_MAX_HEAD
    rep stosb
    lea rdi, [big]
    mov esi, HTTP_MAX_HEAD
    call at_edge
    CHECK_EQ rax, -431

    ; 100 headers are accepted, 101 are not
    push rbx
    %assign n 99
    %rep 2
    TEXT rsi, rdx, `GET / HTTP/1.1\r\nHost: h\r\n`
    lea rdi, [big]
    call mem_copy
    mov rdi, rax
    mov ebx, n
.more_%[n]:
    TEXT rsi, rdx, `a:b\r\n`
    call mem_copy
    mov rdi, rax
    dec ebx
    jnz .more_%[n]
    mov word [rdi], 0x0a0d
    lea rsi, [rdi + 2]
    lea rdi, [big]
    sub rsi, rdi
    mov rbx, rsi
    call at_edge
    %if n == 99
    CHECK_EQ rax, rbx
    CHECK_EQ qword [req + REQ.header_count], 100
    %else
    CHECK_EQ rax, -431
    %endif
    %assign n n + 1
    %endrep
    pop rbx
    ret

section .rodata
sample: db `\r\nPOST /api/x?q=1 HTTP/1.1\r\nHost: example\r\nContent-Length: 7\r\nConnection: keep-alive, close\r\nX-Y:  z \r\n\r\n`
sample_len equ $ - sample

section .text

; every strict prefix of a valid head is "incomplete"
FUNC test_http_truncation
    push rbx
    xor ebx, ebx
.next:
    lea rdi, [sample]
    mov rsi, rbx
    call at_edge
    CHECK_EQ rax, 0
    inc rbx
    cmp rbx, sample_len
    jb .next
    lea rdi, [sample]
    mov esi, sample_len
    call at_edge
    CHECK_EQ rax, sample_len
    pop rbx
    ret

; next_random() -> rax        (xorshift64, fixed seed: failures reproduce)
next_random:
    mov rax, [rng]
    mov rcx, rax
    shl rcx, 13
    xor rax, rcx
    mov rcx, rax
    shr rcx, 7
    xor rax, rcx
    mov rcx, rax
    shl rcx, 17
    xor rax, rcx
    mov [rng], rax
    ret

; Mutate and truncate the sample many times. Every result must be one of the
; documented ones, and nothing may fault.
FUNC test_http_fuzz
    push rbx
    push r12
    push r13
    mov rax, 0x9e3779b97f4a7c15
    mov [rng], rax
    mov ebx, 300000
.round:
    lea rdi, [big]
    lea rsi, [sample]
    mov edx, sample_len
    call mem_copy

    call next_random
    and eax, 7
    lea r12d, [rax + 1]             ; 1-8 mutations
.mutate:
    call next_random
    xor edx, edx
    mov ecx, sample_len
    div rcx
    mov r13, rdx                    ; position
    call next_random
    test eax, 0x100
    jz .any_byte
    ; bias towards the bytes the grammar cares about
    and eax, 7
    TEXT rsi, rdx, `\r\n :,?/\x00`
    mov al, [rsi + rax]
.any_byte:
    lea rcx, [big]
    mov [rcx + r13], al
    dec r12d
    jnz .mutate

    mov r13d, sample_len
    call next_random
    test eax, 3
    jnz .parse
    shr rax, 8
    xor edx, edx
    mov ecx, sample_len
    div rcx
    mov r13, rdx                    ; truncate
.parse:
    lea rdi, [big]
    mov rsi, r13
    call at_edge
    test rax, rax
    jz .good
    js .status
    cmp rax, r13
    jbe .good
    jmp .bad
.status:
    cmp rax, -400
    je .good
    cmp rax, -431
    je .good
    cmp rax, -501
    je .good
    cmp rax, -505
    je .good
.bad:
    CHECK_EQ rax, 0
    jmp .done
.good:
    dec ebx
    jnz .round
.done:
    pop r13
    pop r12
    pop rbx
    ret
