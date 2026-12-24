; Minimal server-rendered pages: /view/:id and /view/url/:id, with the form
; that asks for the password of protected content.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern res_header, ralloc, sb_new, reply_html, reply_redirect, not_found
extern api_internal, read_body, content_type_is, form_get, req_method_post
extern query_get, sb_put, sb_putc, pct_encode, trim, mem_eq, mem_eq_nocase
extern sanitize_filename, find_file, query_token_ok, check_file_password
extern url_find, check_url_password, put_path
extern st_urls_route

%define FORM_LIMIT 4096
%define F_ID       0
%define F_NAME     1
%define F_PASSWORD 3
%define F_EXPIRED  5

section .rodata
LSTR h_cache, "cache-control"
LSTR v_nostore, "no-store"
LSTR h_nosniff, "x-content-type-options"
LSTR v_nosniff, "nosniff"
LSTR h_csp, "content-security-policy"
LSTR v_csp, "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'"
LSTR form_type, "application/x-www-form-urlencoded"
LSTR k_password, "password"
LSTR k_token, "token"
LSTR type_file, "file"
LSTR v_true, "true"
LSTR thumbnail_prefix, ".thumbnail"
LSTR t_protected, "Password required"
LSTR m_wrong, "Incorrect password."
LSTR m_slow, "Too many attempts. Wait a moment and try again."
page_head: db '<!doctype html><html lang="en"><head><meta charset="utf-8">'
    db '<meta name="viewport" content="width=device-width,initial-scale=1">'
    db '<meta name="robots" content="noindex,nofollow">'
    db '<style>body{font-family:system-ui,sans-serif;max-width:32rem;margin:4rem auto;padding:0 1rem;'
    db 'overflow-wrap:anywhere}input,button{font:inherit;padding:.4rem .6rem}</style><title>'
page_head_len equ $ - page_head
LSTR page_body, "</title></head><body><h1>"
LSTR page_after, "</h1>"
LSTR page_end, "</body></html>"
LSTR form_html, '<form method="post"><input type="password" name="password" autocomplete="off" required autofocus aria-label="Password"> <button>Open</button></form>'

section .text

; html_escape(sb, ptr, len)
html_escape:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
.next:
    cmp r12, r13
    jae .out
    movzx eax, byte [r12]
    inc r12
    mov rdi, rbx
    cmp al, '&'
    je .amp
    cmp al, '<'
    je .lt
    cmp al, '>'
    je .gt
    cmp al, '"'
    je .quot
    cmp al, "'"
    je .apos
    mov esi, eax
    call sb_putc
    jmp .next
.amp:
    SBL "&amp;"
    jmp .next
.lt:
    SBL "&lt;"
    jmp .next
.gt:
    SBL "&gt;"
    jmp .next
.quot:
    SBL "&#34;"
    jmp .next
.apos:
    SBL "&#39;"
    jmp .next
.out:
    pop r13
    pop r12
    pop rbx
    ret

; page_open(title, len) -> rax = a builder holding the page up to its content
page_open:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    imul rdi, rsi, 16
    add rdi, 4096
    call sb_new
    mov rbx, rax
    mov rdi, rax
    lea rsi, [page_head]
    mov edx, page_head_len
    call sb_put
    mov rsi, r12
    mov rdx, r13
    call html_escape
    SBM page_body, page_body_len
    mov rsi, r12
    mov rdx, r13
    call html_escape
    SBM page_after, page_after_len
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

; page_send(sb, status)
page_send:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rsi, [page_end]
    mov edx, page_end_len
    call sb_put
    lea rdi, [h_cache]
    mov esi, h_cache_len
    lea rdx, [v_nostore]
    mov ecx, v_nostore_len
    call res_header
    lea rdi, [h_nosniff]
    mov esi, h_nosniff_len
    lea rdx, [v_nosniff]
    mov ecx, v_nosniff_len
    call res_header
    lea rdi, [h_csp]
    mov esi, h_csp_len
    lea rdx, [v_csp]
    mov ecx, v_csp_len
    call res_header
    mov rdi, r12
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_html
    add rsp, 8
    pop r12
    pop rbx
    ret

; password_page(error, len, status): error may be 0
password_page:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    lea rdi, [t_protected]
    mov esi, t_protected_len
    call page_open
    mov rbx, rax
    mov rdi, rax
    test r12, r12
    jz .form
    SBL "<p>"
    mov rsi, r12
    mov rdx, r13
    call html_escape
    SBL "</p>"
.form:
    SBM form_html, form_html_len
    mov rdi, rbx
    mov rsi, r14
    call page_send
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ask_again(): a wrong or missing password
ask_again:
    lea rdi, [m_wrong]
    mov esi, m_wrong_len
    mov edx, 403
    jmp password_page

; slow_down(): over the rate limit; replaces the API's reply rate_check made
slow_down:
    lea rdi, [m_slow]
    mov esi, m_slow_len
    mov edx, 429
    jmp password_page

; form_password() -> rax = the posted password, trimmed | 0, rdx
; rax = -1 when a reply has been made already.
form_password:
    push rbx
    lea rdi, [form_type]
    mov esi, form_type_len
    call content_type_is
    test eax, eax
    jz .none
    mov edi, FORM_LIMIT
    call read_body
    test rax, rax
    jz .replied
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [k_password]
    mov ecx, k_password_len
    call form_get
    test rax, rax
    jz .none
    mov rdi, rax
    mov rsi, rdx
    call trim
    test rdx, rdx
    jz .none
    pop rbx
    ret
.none:
    xor eax, eax
    xor edx, edx
    pop rbx
    ret
.replied:
    mov rax, -1
    pop rbx
    ret

; see_other(route, route_len, name, name_len, token, token_len)
see_other:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov rbp, r9
    imul rdi, r15, 3
    add rdi, rbp
    add rdi, r13
    add rdi, 32
    call sb_new
    mov [rsp], rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    mov r8, r15
    call put_path
    SBL "?token="
    mov rsi, rbx
    mov rdx, rbp
    call sb_put
    mov rax, [rsp]
    mov edi, 303
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    call reply_redirect
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

section .rodata
LSTR raw_route, "/raw"
section .text

; CELL ptr_reg, len_reg, column   (from the row in rbx)
%macro CELL 3
    mov %1, [rbx + ROW_CELLS + (%3) * CELL_SIZE]
    mov %2, [rbx + ROW_CELLS + (%3) * CELL_SIZE + 8]
%endmacro

; view_file(name, len): GET and POST /view/:id
FUNC view_file
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call sanitize_filename
    test eax, eax
    jz .missing
    mov rdi, r12
    mov rsi, r13
    call find_file
    test rax, rax
    js .internal
    jz .missing
    mov rbx, rax
    CELL rdi, rsi, F_EXPIRED
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jnz .missing
    CELL r12, r13, F_NAME
    cmp r13, thumbnail_prefix_len
    jb .visible
    mov rdi, r12
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    call mem_eq_nocase
    test eax, eax
    jnz .missing
.visible:
    xor r14d, r14d              ; a token to put on the link
    xor r15d, r15d
    CELL rax, rcx, F_PASSWORD
    test rax, rax
    jz .show
    test rcx, rcx
    jz .show
    cmp qword [req_method_post], 0
    je .with_token

    call form_password
    cmp rax, -1
    je .out
    test rax, rax
    jz .wrong
    mov r14, rax
    mov r15, rdx
    ; the same count as POST /api/user/files/:id/password
    RATE 5, 2, 1, 0, .limited
    CELL rdi, rsi, F_ID
    mov rdx, r14
    mov rcx, r15
    call check_file_password
    test rax, rax
    jz .failed_check
    mov r8, rax
    mov r9, rdx
    lea rdi, [raw_route]
    mov esi, raw_route_len
    mov rdx, r12
    mov rcx, r13
    call see_other
    jmp .out
.failed_check:
    cmp ecx, 3005
    je .wrong
    jmp .internal

.with_token:
    CELL rdx, rcx, F_ID
    lea rdi, [type_file]
    mov esi, type_file_len
    call query_token_ok
    test eax, eax
    jnz .token_ok
    xor edi, edi
    xor esi, esi
    mov edx, 200
    call password_page
    jmp .out
.token_ok:
    mov r14d, 1                 ; the link needs the token too

.show:
    mov rdi, r12
    mov rsi, r13
    call page_open
    mov r15, rax
    mov rdi, rax
    SBL '<p><a href="/raw/'
    mov rsi, r12
    mov rdx, r13
    call pct_encode             ; leaves nothing HTML would read
    test r14d, r14d
    jz .link_end
    mov rdi, r15
    call put_query_token
.link_end:
    SBL '">Open file</a></p>'
    mov rdi, r15
    mov esi, 200
    call page_send
    jmp .out
.wrong:
    call ask_again
    jmp .out
.limited:
    call slow_down
    jmp .out
.missing:
    call not_found
    jmp .out
.internal:
    call api_internal
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; put_query_token(sb): "?token=<the request's token>". The token has been
; verified, so it is hex and dots.
put_query_token:
    push rbx
    mov rbx, rdi
    SBL "?token="
    lea rdi, [k_token]
    mov esi, k_token_len
    call query_get
    mov rsi, rax
    mov rdi, rbx
    call sb_put
    pop rbx
    ret

; view_url(id, len): GET and POST /view/url/:id
FUNC view_url
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call url_find
    test rax, rax
    js .internal
    jz .missing
    mov rbx, rax
    CELL rax, rcx, 1            ; password
    test rax, rax
    jz .missing
    CELL r14, r15, 0            ; id
    cmp qword [req_method_post], 0
    jne .post
    xor edi, edi
    xor esi, esi
    mov edx, 200
    call password_page
    jmp .out
.post:
    call form_password
    cmp rax, -1
    je .out
    test rax, rax
    jz .wrong
    mov r12, rax
    mov r13, rdx
    ; the same count as POST /api/user/urls/:id/password
    RATE 4, 2, 1, 0, .limited
    mov rdx, r12
    mov rcx, r13
    mov rdi, r14
    mov rsi, r15
    call check_url_password
    test rax, rax
    jz .failed_check
    mov r8, rax
    mov r9, rdx
    mov rdi, [st_urls_route]
    mov rsi, [st_urls_route + 8]
    mov rdx, r14
    mov rcx, r15
    call see_other
    jmp .out
.failed_check:
    cmp ecx, 9000
    je .internal
.wrong:
    call ask_again
    jmp .out
.limited:
    call slow_down
    jmp .out
.missing:
    call not_found
    jmp .out
.internal:
    call api_internal
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
