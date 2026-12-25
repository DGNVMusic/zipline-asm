; A small mustache for the HTML pages. Data is a parsed JSON tree; every value
; is HTML-escaped on the way out, and there is no way to write one unescaped.
;
;   {{path}}              a value; path may be dotted, "." is the current item
;   {{path|bytes}}        a size, "1.5 MB"
;   {{path|date}}         an ISO time as "2026-01-31 13:45 UTC"
;   {{path|url}}          percent-encoded, for use inside a URL
;   {{#path}}..{{/path}}  once per element, or once if the value is truthy
;   {{^path}}..{{/path}}  when it is not
;   {{?path}}..{{/path}}  once if truthy, whatever it is: a list's wrapper
;   {{%ns:key}}           a translation; "count" picks the plural form
;   {{>name}}             another template

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern json_get, mem_eq, sb_put, sb_putc, sb_put_u64, pct_encode, parse_u64
extern i18n_get

%define DEPTH_MAX 16

; TEMPLATE name: src/web/templates/<name>.html
%macro TEMPLATE 1
section .rodata
%%name: db %1
%%name_len equ $ - %%name
%%body: incbin %strcat("src/web/templates/", %1, ".html")
%%end:
section .data
    dq %%name, %%name_len, %%body, %%end - %%body
%endmacro
%define TEMPLATE_size 32

section .data
align 8
templates:
    TEMPLATE "head"
    TEMPLATE "foot"
    TEMPLATE "login"
    TEMPLATE "setup"
    TEMPLATE "leave"
    TEMPLATE "home"
    TEMPLATE "files"
    TEMPLATE "file"
    TEMPLATE "upload_file"
    TEMPLATE "upload_text"
    TEMPLATE "uploaded"
    TEMPLATE "urls"
    TEMPLATE "url"
    TEMPLATE "settings"
    TEMPLATE "message"
    TEMPLATE "request"
    TEMPLATE "folders"
    TEMPLATE "folder"
    TEMPLATE "tags"
    TEMPLATE "requests"
    TEMPLATE "request_edit"
    TEMPLATE "metrics"
    TEMPLATE "users"
    TEMPLATE "user"
    TEMPLATE "invites"
    TEMPLATE "server_settings"
    TEMPLATE "server_actions"
    TEMPLATE "public_folder"
    TEMPLATE "register"
    TEMPLATE "view_settings"
    TEMPLATE "exports"
    TEMPLATE "organise"
    TEMPLATE "mfa"
templates_end:

section .rodata
LSTR n_count, "count"
LSTR f_bytes, "bytes"
LSTR f_date, "date"
LSTR f_url, "url"
LSTR e_amp, "&amp;"
LSTR e_lt, "&lt;"
LSTR e_gt, "&gt;"
LSTR e_quot, "&quot;"
LSTR e_apos, "&#39;"
LSTR v_true, "true"
LSTR u_b, " B"
LSTR u_kb, " KB"
LSTR u_mb, " MB"
LSTR u_gb, " GB"
LSTR u_tb, " TB"
LSTR v_utc, " UTC"
section .data
align 8
units:  dq u_b, u_b_len, u_kb, u_kb_len, u_mb, u_mb_len, u_gb, u_gb_len, u_tb, u_tb_len

section .bss align=8
t_sb:    resq 1
t_lang:  resq 1
t_stack: resq DEPTH_MAX
t_depth: resq 1

section .text

; html_escape(sb, ptr, len): preserves rdi
FUNC html_escape
    push rbx
    push r12
    push r13
    mov rbx, rsi
    lea r12, [rsi + rdx]
.next:
    cmp rbx, r12
    jae .out
    movzx esi, byte [rbx]
    inc rbx
%macro ENTITY 2
    cmp esi, %1
    jne %%other
    lea rsi, [%2]
    mov edx, %2_len
    call sb_put
    jmp .next
%%other:
%endmacro
    ENTITY '&', e_amp
    ENTITY '<', e_lt
    ENTITY '>', e_gt
    ENTITY '"', e_quot
    ENTITY "'", e_apos
    call sb_putc
    jmp .next
.out:
    pop r13
    pop r12
    pop rbx
    ret

; tpl_render(sb, name, name_len, data, lang)
FUNC tpl_render
    mov [t_sb], rdi
    mov [t_lang], r8
    mov [t_stack], rcx
    mov qword [t_depth], 1
    mov rdi, rsi
    mov rsi, rdx
    ; fall through

; partial(name, len): render a template by name; unknown names render nothing
partial:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    lea rbx, [templates]
.find:
    lea rax, [templates_end]
    cmp rbx, rax
    jae .out
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    mov rdx, r12
    mov rcx, r13
    call mem_eq
    test eax, eax
    jnz .found
    add rbx, TEMPLATE_size
    jmp .find
.found:
    mov rdi, [rbx + 16]
    mov rsi, [rbx + 24]
    add rsi, rdi
    call render
.out:
    pop r13
    pop r12
    pop rbx
    ret

; find_pair(ptr, end, char) -> rax = the next "cc" | 0
find_pair:
    mov rax, rdi
    lea rcx, [rsi - 1]
.next:
    cmp rax, rcx
    jae .none
    cmp [rax], dl
    jne .step
    cmp [rax + 1], dl
    je .out
.step:
    inc rax
    jmp .next
.none:
    xor eax, eax
.out:
    ret

; render(start, end)
render:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi                    ; cursor
    mov r12, rsi                    ; end
.loop:
    cmp rbx, r12
    jae .out
    mov rdi, rbx
    mov rsi, r12
    mov dl, '{'
    call find_pair
    test rax, rax
    jz .rest
    mov r13, rax                    ; "{{"
    mov rdi, [t_sb]
    mov rsi, rbx
    mov rdx, r13
    sub rdx, rbx
    call sb_put
    lea rdi, [r13 + 2]
    mov rsi, r12
    mov dl, '}'
    call find_pair
    test rax, rax
    jz .out                         ; an unclosed tag ends the page
    lea r13, [r13 + 2]              ; the tag
    mov r14, rax
    sub r14, r13                    ; its length
    lea rbx, [rax + 2]              ; after it
    test r14, r14
    jz .loop
    mov al, [r13]
    cmp al, '#'
    je .section
    cmp al, '^'
    je .section
    cmp al, '?'
    je .section
    cmp al, '%'
    je .translate
    cmp al, '>'
    je .include
    mov rdi, r13
    mov rsi, r14
    call variable
    jmp .loop
.translate:
    lea rdi, [r13 + 1]
    lea rsi, [r14 - 1]
    call translate
    jmp .loop
.include:
    lea rdi, [r13 + 1]
    lea rsi, [r14 - 1]
    call partial
    jmp .loop

.section:
    ; the matching close: nesting counts, names are not compared
    mov rbp, rbx                    ; scan position
    xor r15d, r15d                  ; depth
.scan:
    mov rdi, rbp
    mov rsi, r12
    mov dl, '{'
    call find_pair
    test rax, rax
    jz .out
    lea rbp, [rax + 2]
    cmp rbp, r12
    jae .out
    cmp byte [rbp], '#'
    je .deeper
    cmp byte [rbp], '^'
    je .deeper
    cmp byte [rbp], '?'
    je .deeper
    cmp byte [rbp], '/'
    jne .scan
    test r15, r15
    jz .closed
    dec r15
    jmp .scan
.deeper:
    inc r15
    jmp .scan
.closed:
    lea r15, [rbp - 2]              ; end of the block
    mov rdi, rbp
    mov rsi, r12
    mov dl, '}'
    call find_pair
    test rax, rax
    jz .out
    lea rbp, [rax + 2]              ; after the close
    lea rdi, [r13 + 1]
    lea rsi, [r14 - 1]
    call lookup
    mov r14, rax                    ; the value
    mov rdi, rax
    call truthy
    cmp byte [r13], '^'
    je .inverted
    test eax, eax
    jz .skip
    cmp byte [r13], '?'
    je .once
    cmp qword [r14 + JSON.type], J_ARRAY
    je .each
    cmp qword [r14 + JSON.type], J_OBJECT
    je .once_pushed
.once:
    mov rdi, rbx
    mov rsi, r15
    call render
    jmp .skip
.inverted:
    test eax, eax
    jnz .skip
    jmp .once
.once_pushed:
    mov rax, [t_depth]
    cmp rax, DEPTH_MAX
    jae .skip
    lea rcx, [t_stack]
    mov [rcx + rax * 8], r14
    inc qword [t_depth]
    mov rdi, rbx
    mov rsi, r15
    call render
    dec qword [t_depth]
    jmp .skip
.each:
    mov r14, [r14 + JSON.child]
.element:
    test r14, r14
    jz .skip
    mov rax, [t_depth]
    cmp rax, DEPTH_MAX
    jae .skip
    lea rcx, [t_stack]
    mov [rcx + rax * 8], r14
    inc qword [t_depth]
    mov rdi, rbx
    mov rsi, r15
    call render
    dec qword [t_depth]
    mov r14, [r14 + JSON.next]
    jmp .element
.skip:
    mov rbx, rbp
    jmp .loop

.rest:
    mov rdi, [t_sb]
    mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    call sb_put
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; truthy(node) -> eax = 1 | 0
truthy:
    xor eax, eax
    test rdi, rdi
    jz .out
    mov rcx, [rdi + JSON.type]
    cmp rcx, J_NULL
    je .out
    cmp rcx, J_FALSE
    je .out
    cmp rcx, J_STRING
    je .length
    cmp rcx, J_ARRAY
    je .length
    cmp rcx, J_NUMBER
    jne .yes
    cmp qword [rdi + JSON.len], 1
    jne .yes
    mov rcx, [rdi + JSON.ptr]
    cmp byte [rcx], '0'
    je .out
    jmp .yes
.length:
    cmp qword [rdi + JSON.len], 0
    je .out
.yes:
    mov eax, 1
.out:
    ret

; lookup(path, len) -> rax = node | 0: the first part is searched from the
; innermost context outwards
lookup:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; segment
    lea r13, [rdi + rsi]            ; end
    cmp rsi, 1
    jne .split
    cmp byte [rdi], '.'
    jne .split
    mov rax, [t_depth]
    lea rcx, [t_stack]
    mov rax, [rcx + rax * 8 - 8]
    jmp .out
.split:
    mov r14, r12
.first:
    cmp r14, r13
    jae .search
    cmp byte [r14], '.'
    je .search
    inc r14
    jmp .first
.search:
    mov r15, [t_depth]
.frame:
    test r15, r15
    jz .none
    dec r15
    lea rax, [t_stack]
    mov rdi, [rax + r15 * 8]
    mov rsi, r12
    mov rdx, r14
    sub rdx, r12
    call json_get
    test rax, rax
    jz .frame
.descend:
    cmp r14, r13
    jae .out
    mov rbx, rax
    lea r12, [r14 + 1]
    mov r14, r12
.segment:
    cmp r14, r13
    jae .step
    cmp byte [r14], '.'
    je .step
    inc r14
    jmp .segment
.step:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r14
    sub rdx, r12
    call json_get
    test rax, rax
    jnz .descend
.none:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; variable(tag, len): "path" or "path|filter"
variable:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    xor r14d, r14d                  ; filter
    xor r15d, r15d                  ; its length
    xor ecx, ecx
.bar:
    cmp rcx, r13
    jae .look
    cmp byte [r12 + rcx], '|'
    je .split
    inc rcx
    jmp .bar
.split:
    lea r14, [r12 + rcx + 1]
    mov r15, r13
    sub r15, rcx
    dec r15
    mov r13, rcx
.look:
    mov rdi, r12
    mov rsi, r13
    call lookup
    test rax, rax
    jz .out
    mov rbx, rax
    cmp qword [rbx + JSON.type], J_TRUE
    jne .not_true
    mov rdi, [t_sb]
    lea rsi, [v_true]
    mov edx, v_true_len
    call sb_put
    jmp .out
.not_true:
    cmp qword [rbx + JSON.type], J_STRING
    je .text
    cmp qword [rbx + JSON.type], J_NUMBER
    jne .out
.text:
    mov r12, [rbx + JSON.ptr]
    mov r13, [rbx + JSON.len]
    test r14, r14
    jz .plain
%macro FILTER 2
    mov rdi, r14
    mov rsi, r15
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz %2
%endmacro
    FILTER f_bytes, .bytes
    FILTER f_date, .date
    FILTER f_url, .url
.plain:
    mov rdi, [t_sb]
    mov rsi, r12
    mov rdx, r13
    call html_escape
    jmp .out
.url:
    mov rdi, [t_sb]
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    jmp .out
.date:
    cmp r13, 16
    jb .plain
    mov rdi, [t_sb]
    mov rsi, r12
    mov edx, 10
    call html_escape
    mov esi, ' '
    call sb_putc
    lea rsi, [r12 + 11]
    mov edx, 5
    call html_escape
    lea rsi, [v_utc]
    mov edx, v_utc_len
    call sb_put
    jmp .out
.bytes:
    ; whole bytes: a fraction (an average) is cut off
    xor ecx, ecx
    xor eax, eax
.digit:
    cmp rcx, r13
    jae .size
    movzx edx, byte [r12 + rcx]
    sub edx, '0'
    cmp edx, 9
    ja .size
    imul rax, rax, 10
    add rax, rdx
    inc rcx
    jmp .digit
.size:
    call put_bytes
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; bytes_text(sb, count): a size as the pages show it
FUNC bytes_text
    push rbx
    push r12
    push r13
    mov rbx, [t_sb]
    mov [t_sb], rdi
    mov rax, rsi
    call put_bytes
    mov [t_sb], rbx
    pop r13
    pop r12
    pop rbx
    ret

; put_bytes(rax = count): two decimals at most, as the `bytes` package
put_bytes:
    push rbx
    push r12
    push r13
    mov r12, rax
    xor ebx, ebx                    ; unit
    mov r13d, 1                     ; its size
.unit:
    cmp rbx, 4
    jae .scaled
    mov rax, r13
    shl rax, 10
    cmp r12, rax
    jb .scaled
    mov r13, rax
    inc rbx
    jmp .unit
.scaled:
    ; hundredths, rounded
    mov rax, r12
    mov ecx, 100
    mul rcx
    mov rcx, r13
    shr rcx, 1
    add rax, rcx
    adc rdx, 0
    div r13
    xor edx, edx
    mov ecx, 100
    div rcx
    mov r12, rdx                    ; hundredths
    mov rsi, rax
    mov rdi, [t_sb]
    call sb_put_u64
    test r12, r12
    jz .unit_name
    mov esi, '.'
    call sb_putc
    mov rax, r12
    xor edx, edx
    mov ecx, 10
    div rcx
    mov r12, rdx
    lea esi, [rax + '0']
    mov rdi, [t_sb]
    call sb_putc
    test r12, r12
    jz .unit_name
    lea esi, [r12 + '0']
    call sb_putc
.unit_name:
    shl rbx, 4
    lea rax, [units]
    mov rdi, [t_sb]
    mov rsi, [rax + rbx]
    mov rdx, [rax + rbx + 8]
    call sb_put
    pop r13
    pop r12
    pop rbx
    ret

; translate(key, len): "count" in the context picks the plural; "{{x}}" in the
; text takes x from the context, and the markup of upstream's strings is dropped
translate:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, -1
    lea rdi, [n_count]
    mov esi, n_count_len
    call lookup
    test rax, rax
    jz .get
    cmp qword [rax + JSON.type], J_NUMBER
    jne .get
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call parse_u64
    test rax, rax
    js .get
    mov r14, rax
.get:
    mov rdi, [t_lang]
    mov rsi, r12
    mov rdx, r13
    mov rcx, r14
    call i18n_get
    mov rbx, rax                    ; cursor
    lea r12, [rax + rdx]            ; end
    mov r13, rax                    ; start of the pending run
.next:
    cmp rbx, r12
    jae .flush_end
    cmp byte [rbx], '<'
    je .markup
    cmp byte [rbx], '{'
    jne .step
    lea rax, [rbx + 1]
    cmp rax, r12
    jae .step
    cmp byte [rax], '{'
    je .value
.step:
    inc rbx
    jmp .next
.markup:
    ; "<b>", "</b>", "<anchor>": dropped. A lone "<" is text.
    mov rcx, rbx
.close:
    inc rcx
    cmp rcx, r12
    jae .step
    cmp byte [rcx], '>'
    jne .close
    lea r14, [rcx + 1]
    jmp .flush_skip
.value:
    lea rdi, [rbx + 2]
    mov rsi, r12
    mov dl, '}'
    call find_pair
    test rax, rax
    jz .step
    lea r14, [rax + 2]              ; resume here
    mov r15, rax                    ; end of the name
    mov rdi, [t_sb]
    mov rsi, r13
    mov rdx, rbx
    sub rdx, r13
    call html_escape
    lea rdi, [rbx + 2]
    mov rsi, r15
    sub rsi, rdi
    call variable
    mov rbx, r14
    mov r13, r14
    jmp .next
.flush_skip:
    mov rdi, [t_sb]
    mov rsi, r13
    mov rdx, rbx
    sub rdx, r13
    call html_escape
    mov rbx, r14
    mov r13, r14
    jmp .next
.flush_end:
    mov rdi, [t_sb]
    mov rsi, r13
    mov rdx, r12
    sub rdx, r13
    call html_escape
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
