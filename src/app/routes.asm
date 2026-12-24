; Request routing. Bodies and error shapes follow upstream.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"

extern mem_eq, sb_init, sb_put, json_escape, arena_alloc
extern cfg_healthcheck, cfg_robots

%define BODY_MAX 65536

section .rodata
LSTR m_get, "GET"
LSTR m_head, "HEAD"
LSTR p_healthcheck, "/api/healthcheck"
LSTR p_robots, "/robots.txt"
LSTR p_api, "/api/"
LSTR type_json, "application/json; charset=utf-8"
LSTR type_text, "text/plain; charset=utf-8"
; TODO(phase 3): upstream also runs SELECT 1 and answers E6003 when it fails.
LSTR body_pass, '{"pass":true}'
LSTR body_healthcheck_off, '{"error":"E9002: Not found","code":9002,"statusCode":404}'
LSTR body_robots, {"User-Agent: *", 10, "Disallow: /"}
LSTR body_not_found, "Not Found"
LSTR body_internal, "Internal Server Error"
LSTR api404_open, '{"message":"Route '
LSTR api404_mid, ':'
LSTR api404_close, ' not found","error":"Not Found","statusCode":404}'

section .text

; REPLY status, type, body         (res in rbx)
%macro REPLY 3
    mov qword [rbx + RES.status], %1
    lea rax, [%2]
    mov [rbx + RES.ctype_ptr], rax
    mov qword [rbx + RES.ctype_len], %2_len
    lea rax, [%3]
    mov [rbx + RES.body_ptr], rax
    mov qword [rbx + RES.body_len], %3_len
%endmacro

; PATH_IS literal: eax = 1 when the request path (req in r12) equals it
%macro PATH_IS 1
    mov rdi, [r12 + REQ.target_ptr]
    mov rsi, [r12 + REQ.path_len]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; route(req, res, arena)
; Fills everything in res except .close, which belongs to the connection.
FUNC route
    push rbx
    push r12
    push r13
    push r14
    sub rsp, SB_size
    mov r12, rdi                ; req
    mov rbx, rsi                ; res
    mov r13, rdx                ; arena
    mov qword [rbx + RES.head_only], 0

    mov rdi, [r12 + REQ.method_ptr]
    mov rsi, [r12 + REQ.method_len]
    lea rdx, [m_head]
    mov ecx, m_head_len
    call mem_eq
    test eax, eax
    jz .not_head
    mov qword [rbx + RES.head_only], 1
    jmp .read_routes
.not_head:
    mov rdi, [r12 + REQ.method_ptr]
    mov rsi, [r12 + REQ.method_len]
    lea rdx, [m_get]
    mov ecx, m_get_len
    call mem_eq
    test eax, eax
    jz .not_found

.read_routes:
    PATH_IS p_healthcheck
    jz .not_healthcheck
    cmp qword [cfg_healthcheck], 0
    je .healthcheck_off
    REPLY 200, type_json, body_pass
    jmp .out
.healthcheck_off:
    REPLY 404, type_json, body_healthcheck_off
    jmp .out
.not_healthcheck:
    PATH_IS p_robots
    jz .not_found
    cmp qword [cfg_robots], 0
    je .not_found
    REPLY 200, type_text, body_robots
    jmp .out

.not_found:
    cmp qword [r12 + REQ.path_len], p_api_len
    jb .plain_not_found
    mov rdi, [r12 + REQ.target_ptr]
    mov esi, p_api_len
    lea rdx, [p_api]
    mov ecx, p_api_len
    call mem_eq
    test eax, eax
    jz .plain_not_found

    mov rdi, r13
    mov esi, BODY_MAX
    call arena_alloc
    test rax, rax
    js .internal
    mov r14, rax
    mov rdi, rsp
    mov rsi, rax
    mov edx, BODY_MAX
    call sb_init
    lea rsi, [api404_open]
    mov edx, api404_open_len
    call sb_put
    mov rsi, [r12 + REQ.method_ptr]         ; token characters only
    mov rdx, [r12 + REQ.method_len]
    call sb_put
    lea rsi, [api404_mid]
    mov edx, api404_mid_len
    call sb_put
    mov rsi, [r12 + REQ.target_ptr]
    mov rdx, [r12 + REQ.target_len]
    call json_escape
    lea rsi, [api404_close]
    mov edx, api404_close_len
    call sb_put

    mov qword [rbx + RES.status], 404
    lea rax, [type_json]
    mov [rbx + RES.ctype_ptr], rax
    mov qword [rbx + RES.ctype_len], type_json_len
    mov [rbx + RES.body_ptr], r14
    mov rax, [rsp + SB.len]
    mov [rbx + RES.body_len], rax
    jmp .out

.plain_not_found:
    REPLY 404, type_text, body_not_found
    jmp .out
.internal:
    REPLY 500, type_text, body_internal
.out:
    add rsp, SB_size
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
