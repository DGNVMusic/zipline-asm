; The "{file.name::upper}" templates of src/lib/parser/index.ts, over a JSON
; document holding what they may name:
;   {"file":..,"url":..,"user":..,"fileRequest":..,"link":..,
;    "metricsUser":..,"metricsZipline":..}          (null: not there)
; "createdAt", "updatedAt" and "deletesAt" of file, url and user are dates.
; Dates are written in UTC as en-US does; a locale or time zone named in a
; template is ignored.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"

extern ralloc, sb_new, req_arena
extern sb_put, sb_putc, sb_put_u64, sb_put_pad, mem_eq, mem_eq_nocase, mem_copy
extern json_get, json_write, b64_encode
extern parse_iso_date, time_civil, time_fmt_http

%define OUT_TOP    65536        ; what one template may expand to
%define OUT_NESTED 16384        ; and one of its "true" and "false" texts
%define DEPTH_LIMIT 8

struc M                         ; one match
    .type  resq 2
    .prop  resq 2
    .mod   resq 2               ; pointer 0: none
    .yes   resq 2               ; inside the quotes; pointer 0: no choice given
    .no    resq 2
endstruc

struc VAL
    .kind resq 1
    .ptr  resq 1                ; its text, as String(value) writes it
    .len  resq 1
endstruc

%define V_NULL   0
%define V_STRING 1
%define V_NUMBER 2
%define V_BOOL   3
%define V_OBJECT 4
%define V_DATE   5

section .rodata
%macro NAMES 1-*
%rep %0 / 2
LSTR %1, %2
%rotate 2
%endrep
%endmacro
NAMES n_file, "file", n_url, "url", n_user, "user", n_request, "fileRequest", n_debug, "debug"
NAMES n_link, "link", n_muser, "metricsUser", n_mzip, "metricsZipline"
NAMES p_password, "password", p_avatar, "avatar", p_passkeys, "passkeys", p_oauth, "oauthProviders", p_tags, "tags"
NAMES p_name, "name", p_original, "originalName", p_created, "createdAt", p_updated, "updatedAt", p_deletes, "deletesAt"
NAMES p_json, "json", p_jsonf, "jsonf", t_debug, "{debug.json"
NAMES u_type, "{unknown_type}", u_property, "{unknown_property}"
NAMES u_modifier, "{unknown_modifier(", u_str, "{unknown_str_modifier(", u_int, "{unknown_int_modifier("
NAMES u_bool, "{unknown_bool_modifier(", u_date, "{unknown_date_modifier(", u_end, ")}"
NAMES m_upper, "upper", m_lower, "lower", m_title, "title", m_length, "length", m_reverse, "reverse"
NAMES m_base64, "base64", m_hex, "hex", m_string, "string", m_exists, "exists", m_istrue, "istrue"
NAMES m_comma, "comma", m_octal, "octal", m_binary, "binary", m_bytes, "bytes"
NAMES m_locale, "locale", m_time, "time", m_date, "date", m_unix, "unix", m_iso, "iso", m_utc, "utc"
NAMES m_year, "year", m_month, "month", m_day, "day", m_hour, "hour", m_minute, "minute", m_second, "second"
NAMES m_ampm, "ampm"
NAMES s_true, "true", s_false, "false", s_null, "null", s_object, "[object Object]"
NAMES s_am, "am", s_pm, "pm", s_b, " B", s_kb, " KB", s_mb, " MB", s_gb, " GB", s_tb, " TB", s_pb, " PB"
NAMES s_gmt, " GMT+0000 (Coordinated Universal Time)"
days_text:   db "SunMonTueWedThuFriSat"
months_text: db "JanFebMarAprMayJunJulAugSepOctNovDec"

section .data
align 8
types:
    dq n_file, n_file_len, n_url, n_url_len, n_user, n_user_len, n_request, n_request_len
    dq n_debug, n_debug_len, n_link, n_link_len, n_muser, n_muser_len, n_mzip, n_mzip_len
    dq 0
hidden:
    dq p_password, p_password_len, p_avatar, p_avatar_len, p_passkeys, p_passkeys_len
    dq p_oauth, p_oauth_len, p_tags, p_tags_len, 0
byte_units:
    dq s_b, s_b_len, s_kb, s_kb_len, s_mb, s_mb_len, s_gb, s_gb_len, s_tb, s_tb_len, s_pb, s_pb_len

section .bss align=8
p_root:   resq 1
p_debug:  resq 1
p_failed: resq 1

section .text

; tmpl_begin(root): the document the following templates read
FUNC tmpl_begin
    mov [p_root], rdi
    mov qword [p_debug], 0
    mov qword [p_failed], 0
    ret

; tmpl_render(sb, ptr, len) -> 0 | -1: append what the template expands to.
; -1: it is too long, or asks base64 of text outside Latin-1.
FUNC tmpl_render
    sub rsp, 8
    xor ecx, ecx
    call render
    add rsp, 8
    xor eax, eax
    cmp qword [p_failed], 0
    je .out
    mov rax, -1
.out:
    ret

; wants_debug(r12 = ptr, r13 = end): sets p_debug when "{debug.json}" or
; "{debug.jsonf::..}" occurs
wants_debug:
    push rbx
    push r12
    sub rsp, 8
.next:
    lea rax, [r12 + t_debug_len + 1]
    cmp rax, r13
    ja .out
    mov rdi, r12
    mov esi, t_debug_len
    lea rdx, [t_debug]
    mov ecx, t_debug_len
    call mem_eq_nocase
    test eax, eax
    jz .skip
    lea rbx, [r12 + t_debug_len]
    movzx eax, byte [rbx]
    or al, 32
    cmp al, 'f'
    jne .closing
    inc rbx
.closing:
    cmp rbx, r13
    jae .skip
    cmp byte [rbx], '}'
    je .yes
    lea rax, [rbx + 2]
    cmp rax, r13
    ja .skip
    cmp word [rbx], "::"
    je .yes
.skip:
    inc r12
    jmp .next
.yes:
    mov qword [p_debug], 1
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; render(sb, ptr, len, depth): parseString
render:
    push rbp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, M_size + 8
    mov r14, rdi                    ; where it goes
    mov r12, rsi
    lea r13, [rsi + rdx]
    mov ebp, ecx                    ; depth
    cmp qword [p_debug], 0
    jne .start
    call wants_debug
.start:
    mov edi, OUT_TOP
    mov eax, OUT_NESTED
    test ebp, ebp
    cmovnz edi, eax
    call sb_new
    mov r15, rax                    ; before "\n" is replaced
.next:
    cmp r12, r13
    jae .replace
    cmp byte [r12], '{'
    jne .literal
    mov rdi, r12
    mov rsi, r13
    mov rdx, rsp
    call match
    test rax, rax
    jz .literal
    mov r12, rax
    mov rdi, r15
    mov rsi, rsp
    mov edx, ebp
    call expand
    jmp .next
.literal:
    mov rdi, r15
    movzx esi, byte [r12]
    call sb_putc
    inc r12
    jmp .next
.replace:
    cmp qword [r15 + SB.overflow], 0
    je .fits
    mov qword [p_failed], 1
.fits:
    mov r12, [r15 + SB.ptr]
    mov r13, [r15 + SB.len]
    add r13, r12
    mov rdi, r14
.copy:
    cmp r12, r13
    jae .done
    movzx esi, byte [r12]
    inc r12
    cmp esi, '\'
    jne .put
    cmp r12, r13
    jae .put
    cmp byte [r12], 'n'
    jne .put
    inc r12
    mov esi, 10
.put:
    call sb_putc
    jmp .copy
.done:
    cmp qword [r14 + SB.overflow], 0
    je .out
    mov qword [p_failed], 1
.out:
    add rsp, M_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; ----------------------------------------------------------------- matching ---

; word_char(al) -> ZF clear for [A-Za-z0-9_]          (clobbers ecx)
word_char:
    movzx ecx, al
    or ecx, 32
    sub ecx, 'a'
    cmp ecx, 25
    jbe .yes
    movzx ecx, al
    sub ecx, '0'
    cmp ecx, 9
    jbe .yes
    cmp al, '_'
    je .yes
    xor ecx, ecx
    ret
.yes:
    or ecx, 1
    ret

; mod_char(al) -> ZF clear for [\w<>=^$~/]
mod_char:
    cmp al, '<'
    je .yes
    cmp al, '>'
    je .yes
    cmp al, '='
    je .yes
    cmp al, '^'
    je .yes
    cmp al, '$'
    je .yes
    cmp al, '~'
    je .yes
    cmp al, '/'
    je .yes
    jmp word_char
.yes:
    or ecx, 1
    ret

; match(at "{", end, M) -> rax = what follows the placeholder | 0
match:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov rdi, rdx
    mov ecx, M_size / 8
    xor eax, eax
    rep stosq
    inc r12                         ; "{"
    lea rbx, [types]
.type:
    cmp qword [rbx], 0
    je .no
    mov r15, [rbx + 8]
    lea rax, [r12 + r15 + 1]
    cmp rax, r13
    ja .other_type
    cmp byte [r12 + r15], '.'
    jne .other_type
    mov rdi, r12
    mov rsi, r15
    mov rdx, [rbx]
    mov rcx, r15
    call mem_eq_nocase
    test eax, eax
    jnz .typed
.other_type:
    add rbx, 16
    jmp .type
.typed:
    mov [r14 + M.type], r12
    mov [r14 + M.type + 8], r15
    lea r12, [r12 + r15 + 1]
    mov [r14 + M.prop], r12
.prop:
    cmp r12, r13
    jae .prop_end
    mov al, [r12]
    call word_char
    jz .prop_end
    inc r12
    jmp .prop
.prop_end:
    mov rax, r12
    sub rax, [r14 + M.prop]
    jz .no
    mov [r14 + M.prop + 8], rax

    ; with a modifier first
    lea rax, [r12 + 2]
    cmp rax, r13
    ja .plain
    cmp word [r12], "::"
    jne .plain
    lea rbx, [r12 + 2]
.mod:
    cmp rbx, r13
    jae .mod_end
    mov al, [rbx]
    call mod_char
    jz .mod_end
    inc rbx
    jmp .mod
.mod_end:
    lea rax, [r12 + 2]
    cmp rbx, rax
    je .plain
    mov rdi, rbx
    mov rsi, r13
    mov rdx, r14
    call tail
    test rax, rax
    jz .plain
    lea rcx, [r12 + 2]
    mov [r14 + M.mod], rcx
    sub rbx, rcx
    mov [r14 + M.mod + 8], rbx
    jmp .out
.plain:
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    call tail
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

; tail(at, end, M) -> rax = what follows "}" | 0: an optional "::locale" or
; ["yes"||"no"] and the closing brace
tail:
    cmp rdi, rsi
    jae .no
    lea rax, [rdi + 2]
    cmp rax, rsi
    ja .brace
    cmp word [rdi], "::"
    jne .choice
    ; a locale: at least one character, no blanks, up to the first "}"
    lea rax, [rdi + 3]
.locale:
    cmp rax, rsi
    jae .no
    movzx ecx, byte [rax - 1]
    cmp ecx, ' '
    je .no
    lea r8d, [rcx - 9]
    cmp r8d, 4
    jbe .no
    cmp byte [rax], '}'
    je .located
    inc rax
    jmp .locale
.located:
    inc rax
    ret
.choice:
    cmp word [rdi], '["'
    jne .brace
    lea rax, [rdi + 2]
.first:
    lea rcx, [rax + 4]
    cmp rcx, rsi
    ja .no
    cmp byte [rax], 10
    je .no
    cmp dword [rax], '"||"'
    je .split
    inc rax
    jmp .first
.split:
    lea rcx, [rdi + 2]
    mov [rdx + M.yes], rcx
    mov r8, rax
    sub r8, rcx
    mov [rdx + M.yes + 8], r8
    lea r9, [rax + 4]
    mov rax, r9
.second:
    lea rcx, [rax + 3]
    cmp rcx, rsi
    ja .unsplit
    cmp byte [rax], 10
    je .unsplit
    cmp word [rax], '"]'
    jne .advance
    cmp byte [rax + 2], '}'
    je .closed
.advance:
    inc rax
    jmp .second
.closed:
    mov [rdx + M.no], r9
    mov rcx, rax
    sub rcx, r9
    mov [rdx + M.no + 8], rcx
    add rax, 3
    ret
.unsplit:
    mov qword [rdx + M.yes], 0
    jmp .no
.brace:
    cmp byte [rdi], '}'
    jne .no
    lea rax, [rdi + 1]
    ret
.no:
    xor eax, eax
    ret

; ---------------------------------------------------------------- expanding ---

; one_of(ptr, len, list) -> eax = 1 | 0: list is (pointer, length)..., 0
one_of:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
.next:
    cmp qword [rbx], 0
    je .no
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call mem_eq
    test eax, eax
    jnz .out
    add rbx, 16
    jmp .next
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; (r12, r13) == literal? ZF clear when it is
%macro IS 1
    mov rdi, r12
    mov rsi, r13
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; PUT literal: append to the builder in rbx
%macro PUT 1
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call sb_put
%endmacro

; expand(sb, M, depth)
expand:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, VAL_size + 8
    mov rbx, rdi
    mov r14, rsi                    ; M
    mov r15d, edx                   ; depth

    mov r12, [r14 + M.type]
    mov r13, [r14 + M.type + 8]
    IS n_debug
    jz .document
    cmp qword [p_debug], 0
    je .unknown_type
    xor ebp, ebp                    ; no node: the two made-up members
    jmp .typed
.document:
    mov rdi, [p_root]
    mov rsi, r12
    mov rdx, r13
    call json_get
    test rax, rax
    jz .unknown_type
    cmp qword [rax + JSON.type], J_NULL
    je .unknown_type
    mov rbp, rax
.typed:
    mov r12, [r14 + M.prop]
    mov r13, [r14 + M.prop + 8]
    mov rdi, r12
    mov rsi, r13
    lea rdx, [hidden]
    call one_of
    test eax, eax
    jnz .unknown_property

    ; the value
    mov qword [rsp + VAL.kind], V_NULL
    lea rax, [s_null]
    mov [rsp + VAL.ptr], rax
    mov qword [rsp + VAL.len], s_null_len
    test rbp, rbp
    jz .debug_member
    mov rdi, rbp
    mov rsi, r12
    mov rdx, r13
    call json_get
    test rax, rax
    jz .absent
    mov rdi, rax
    mov rsi, rsp
    call read_value
    ; dates
    cmp qword [rsp + VAL.kind], V_STRING
    jne .found
    IS p_created
    jnz .maybe_date
    IS p_updated
    jnz .maybe_date
    IS p_deletes
    jz .found
.maybe_date:
    mov r12, [r14 + M.type]
    mov r13, [r14 + M.type + 8]
    IS n_file
    jnz .date
    IS n_url
    jnz .date
    IS n_user
    jz .found
.date:
    mov qword [rsp + VAL.kind], V_DATE
    jmp .found
.debug_member:
    IS p_json
    jnz .debug_json
    IS p_jsonf
    jz .absent
.debug_json:
    mov edi, OUT_NESTED * 2
    call sb_new
    mov rbp, rax
    mov rdi, rax
    mov rsi, [p_root]
    call json_write
    mov rax, [rbp + SB.ptr]
    mov [rsp + VAL.ptr], rax
    mov rax, [rbp + SB.len]
    mov [rsp + VAL.len], rax
    mov qword [rsp + VAL.kind], V_STRING
    cmp r13, p_jsonf_len
    jne .found
    mov edi, OUT_NESTED * 3
    call sb_new
    mov r12, rax
    mov rdi, rax
    mov rsi, [rsp + VAL.ptr]
    mov rdx, [rsp + VAL.len]
    call pretty
    mov rax, [r12 + SB.ptr]
    mov [rsp + VAL.ptr], rax
    mov rax, [r12 + SB.len]
    mov [rsp + VAL.len], rax
    jmp .found

.absent:
    ; a name is shown by the modifier even when there is none
    mov r12, [r14 + M.prop]
    mov r13, [r14 + M.prop + 8]
    IS p_name
    jnz .named
    IS p_original
    jz .unknown_property
    jmp .named
.found:
    mov r12, [r14 + M.prop]
    mov r13, [r14 + M.prop + 8]
    IS p_name
    jnz .named
    IS p_original
    jnz .named
    cmp qword [r14 + M.mod], 0
    jne .modify
    cmp qword [rsp + VAL.kind], V_DATE
    je .plain_date
    mov rdi, rbx
    mov rsi, [rsp + VAL.ptr]
    mov rdx, [rsp + VAL.len]
    call sb_put
    jmp .out
.plain_date:
    lea r12, [m_string]
    mov r13d, m_string_len
    jmp .apply
.named:
    cmp qword [r14 + M.mod], 0
    jne .modify
    lea r12, [m_string]
    mov r13d, m_string_len
    jmp .apply
.modify:
    ; the modifier, lower case
    mov r13, [r14 + M.mod + 8]
    lea rdi, [r13 + 1]
    call ralloc
    mov r12, rax
    mov rcx, [r14 + M.mod]
    xor edx, edx
.fold:
    cmp rdx, r13
    jae .apply
    movzx eax, byte [rcx + rdx]
    lea esi, [rax - 'A']
    cmp esi, 25
    ja .folded
    or eax, 32
.folded:
    mov [r12 + rdx], al
    inc rdx
    jmp .fold
.apply:
    mov rdi, rbx
    mov rsi, rsp
    mov rdx, r14
    mov ecx, r15d
    call modify                     ; with r12, r13 = the modifier
    jmp .out
.unknown_type:
    PUT u_type
    jmp .out
.unknown_property:
    PUT u_property
.out:
    add rsp, VAL_size + 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; read_value(node, VAL): String(value)
read_value:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rax, [rbx + JSON.type]
    cmp rax, J_STRING
    je .string
    cmp rax, J_NUMBER
    je .number
    cmp rax, J_TRUE
    je .true
    cmp rax, J_FALSE
    je .false
    cmp rax, J_OBJECT
    je .object
    cmp rax, J_ARRAY
    je .array
    jmp .out                        ; null, as preset
.string:
    mov qword [r12 + VAL.kind], V_STRING
    jmp .text
.number:
    mov qword [r12 + VAL.kind], V_NUMBER
.text:
    mov rax, [rbx + JSON.ptr]
    mov [r12 + VAL.ptr], rax
    mov rax, [rbx + JSON.len]
    mov [r12 + VAL.len], rax
    jmp .out
.true:
    mov qword [r12 + VAL.kind], V_BOOL
    lea rax, [s_true]
    mov [r12 + VAL.ptr], rax
    mov qword [r12 + VAL.len], s_true_len
    jmp .out
.false:
    mov qword [r12 + VAL.kind], V_BOOL
    lea rax, [s_false]
    mov [r12 + VAL.ptr], rax
    mov qword [r12 + VAL.len], s_false_len
    jmp .out
.object:
    mov qword [r12 + VAL.kind], V_OBJECT
    lea rax, [s_object]
    mov [r12 + VAL.ptr], rax
    mov qword [r12 + VAL.len], s_object_len
    jmp .out
.array:
    ; Array.prototype.join(",")
    mov edi, OUT_NESTED
    call sb_new
    mov r13, rax
    mov rbx, [rbx + JSON.child]
.element:
    test rbx, rbx
    jz .joined
    cmp qword [rbx + JSON.type], J_STRING
    jne .not_string
    mov rdi, r13
    mov rsi, [rbx + JSON.ptr]
    mov rdx, [rbx + JSON.len]
    call sb_put
    jmp .separate
.not_string:
    cmp qword [rbx + JSON.type], J_OBJECT
    jne .separate
    mov rdi, r13
    lea rsi, [s_object]
    mov edx, s_object_len
    call sb_put
.separate:
    mov rbx, [rbx + JSON.next]
    test rbx, rbx
    jz .joined
    mov rdi, r13
    mov esi, ','
    call sb_putc
    jmp .element
.joined:
    mov qword [r12 + VAL.kind], V_OBJECT
    mov rax, [r13 + SB.ptr]
    mov [r12 + VAL.ptr], rax
    mov rax, [r13 + SB.len]
    mov [r12 + VAL.len], rax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; choose(sb, M, condition, depth): parseString(yes or no) || yes or no
choose:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, [rsi + M.yes]
    mov r13, [rsi + M.yes + 8]
    test edx, edx
    jnz .chosen
    mov r12, [rsi + M.no]
    mov r13, [rsi + M.no + 8]
.chosen:
    test r13, r13
    jz .out
    cmp ecx, DEPTH_LIMIT
    jae .raw
    lea r15d, [rcx + 1]
    mov rax, [req_arena]
    mov r14, [rax + ARENA.cur]      ; given back below
    mov edi, OUT_NESTED
    call sb_new
    push rax
    push rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    mov ecx, r15d
    call render
    pop rax
    pop rax
    cmp qword [rax + SB.len], 0
    je .release
    mov rdi, rbx
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    call sb_put
    mov rax, [req_arena]
    mov [rax + ARENA.cur], r14
    jmp .out
.release:
    mov rax, [req_arena]
    mov [rax + ARENA.cur], r14
.raw:
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    call sb_put
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; CHOOSE: emit the choice for the condition in eax
%macro CHOOSE 0
    mov edx, eax
    mov rdi, rbx
    mov rsi, r14
    mov ecx, ebp
    call choose
%endmacro

; modify(sb, VAL, M, depth) with r12, r13 = the lower-case modifier
modify:
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 8
    mov rbx, rdi
    mov r15, rsi                    ; VAL
    mov r14, rdx                    ; M
    mov ebp, ecx                    ; depth
    mov rax, [r15 + VAL.kind]
    cmp rax, V_DATE
    je date_modifier
    cmp rax, V_STRING
    je string_modifier
    cmp rax, V_NUMBER
    je number_modifier
    cmp rax, V_BOOL
    je bool_modifier

    ; null, or an object
    cmp qword [r14 + M.yes], 0
    je .unknown
    test r13, r13
    jz .unknown
    mov al, [r12]
    cmp al, '>'
    je .fallback
    cmp al, '='
    je .fallback
    cmp al, '<'
    je .fallback
    cmp al, '~'
    je .fallback
    cmp al, '$'
    je .fallback
    cmp al, '^'
    je .fallback
    IS m_istrue
    jnz .fallback
    IS m_exists
    jz .unknown
.fallback:
    xor eax, eax
    CHOOSE
    jmp modified
.unknown:
    lea rsi, [u_modifier]
    mov edx, u_modifier_len
    jmp unknown

; unknown(rsi, rdx = the opening): "{unknown_..(mod)}"
unknown:
    mov rdi, rbx
    call sb_put
    mov rsi, r12
    mov rdx, r13
    call sb_put
    PUT u_end
modified:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro MOD 2
    IS %1
    jnz %2
%endmacro

bool_modifier:
    MOD m_istrue, .istrue
.unknown:
    lea rsi, [u_bool]
    mov edx, u_bool_len
    jmp unknown
.istrue:
    cmp qword [r14 + M.yes], 0
    je .unknown
    cmp qword [r15 + VAL.len], s_true_len
    sete al
    movzx eax, al
    CHOOSE
    jmp modified

; lower_at(ptr) -> al = the byte, ASCII lower case
%macro LOWER 1
    movzx eax, byte [%1]
    lea ecx, [rax - 'A']
    cmp ecx, 25
    ja %%done
    or eax, 32
%%done:
%endmacro

string_modifier:
    MOD m_upper, .upper
    MOD m_lower, .lower
    MOD m_title, .title
    MOD m_length, .length
    MOD m_reverse, .reverse
    MOD m_base64, .base64
    MOD m_hex, .hex
    MOD m_string, .string
    MOD m_exists, .exists
    test r13, r13
    jz .unknown
    mov al, [r12]
    cmp al, '='
    je .test
    cmp al, '$'
    je .test
    cmp al, '^'
    je .test
    cmp al, '~'
    je .test
.unknown:
    lea rsi, [u_str]
    mov edx, u_str_len
    jmp unknown

.string:
    mov rdi, rbx
    mov rsi, [r15 + VAL.ptr]
    mov rdx, [r15 + VAL.len]
    call sb_put
    jmp modified
.upper:
    xor r14d, r14d                  ; to upper case
    jmp .fold
.lower:
    mov r14d, 1
.fold:
    ; ASCII and the Latin-1 letters; other alphabets are left as they are
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
    add r13, r12
.fold_next:
    cmp r12, r13
    jae modified
    movzx esi, byte [r12]
    inc r12
    cmp esi, 0xc3
    je .latin_letter
    mov eax, 'a'
    mov ecx, 'A'
    test r14d, r14d
    cmovnz eax, ecx                 ; the case being left
    mov ecx, esi
    sub ecx, eax
    cmp ecx, 25
    ja .fold_put
    xor esi, 32
.fold_put:
    mov rdi, rbx
    call sb_putc
    jmp .fold_next
.latin_letter:
    ; U+00C0..DE and E0..FE differ by 32 (C3 80..9E, A0..BE); not x and /
    mov rdi, rbx
    call sb_putc
    cmp r12, r13
    jae modified
    movzx esi, byte [r12]
    inc r12
    test r14d, r14d
    jnz .latin_down
    cmp esi, 0x9f
    jne .not_sharp
    ; "ss" in upper case is "SS"
    mov rdi, rbx
    dec qword [rdi + SB.len]
    mov esi, 'S'
    call sb_putc
    mov esi, 'S'
    jmp .fold_put
.not_sharp:
    lea ecx, [rsi - 0xa0]
    cmp ecx, 30
    ja .fold_put
    cmp esi, 0xb7
    je .fold_put
    sub esi, 32
    jmp .fold_put
.latin_down:
    lea ecx, [rsi - 0x80]
    cmp ecx, 30
    ja .fold_put
    cmp esi, 0x97
    je .fold_put
    add esi, 32
    jmp .fold_put
.title:
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
    test r13, r13
    jz modified
    movzx esi, byte [r12]
    lea eax, [rsi - 'a']
    cmp eax, 25
    ja .titled
    and esi, ~32
.titled:
    mov rdi, rbx
    call sb_putc
    lea rsi, [r12 + 1]
    lea rdx, [r13 - 1]
    call sb_put
    jmp modified
.length:
    ; as JavaScript counts: UTF-16 units
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
    xor ecx, ecx
    xor eax, eax
.length_next:
    cmp rcx, r13
    jae .length_done
    movzx edx, byte [r12 + rcx]
    inc rcx
    cmp dl, 0xf0
    jb .not_astral
    inc rax
.not_astral:
    and dl, 0xc0
    cmp dl, 0x80
    je .length_next
    inc rax
    jmp .length_next
.length_done:
    mov rdi, rbx
    mov rsi, rax
    call sb_put_u64
    jmp modified
.reverse:
    ; by code point
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
.reverse_next:
    test r13, r13
    jz modified
    mov rcx, r13
.back:
    dec rcx
    jz .piece
    mov al, [r12 + rcx]
    and al, 0xc0
    cmp al, 0x80
    je .back
.piece:
    mov rdi, rbx
    lea rsi, [r12 + rcx]
    mov rdx, r13
    sub rdx, rcx
    mov r13, rcx
    call sb_put
    jmp .reverse_next
.hex:
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
    add r13, r12
.hex_next:
    cmp r12, r13
    jae modified
    call next_code_point            ; eax
    cmp eax, 0x10000
    jb .hex_unit
    ; a surrogate pair
    sub eax, 0x10000
    mov r15d, eax
    shr eax, 10
    add eax, 0xd800
    call put_hex
    mov eax, r15d
    and eax, 0x3ff
    add eax, 0xdc00
.hex_unit:
    call put_hex
    jmp .hex_next
.base64:
    ; btoa: every character must fit a byte
    mov r12, [r15 + VAL.ptr]
    mov r13, [r15 + VAL.len]
    lea rdi, [r13 + 1]
    call ralloc
    mov r14, rax                    ; Latin-1
    lea r13, [r12 + r13]
    xor r15d, r15d
.latin:
    cmp r12, r13
    jae .encode
    call next_code_point
    cmp eax, 0xff
    ja .unencodable
    mov [r14 + r15], al
    inc r15
    jmp .latin
.encode:
    lea rdi, [r15 + r15 + 8]
    call ralloc
    mov r12, rax
    mov rdi, rax
    mov rsi, r14
    mov rdx, r15
    xor ecx, ecx
    call b64_encode
    mov rdi, rbx
    mov rsi, r12
    mov rdx, rax
    call sb_put
    jmp modified
.unencodable:
    mov qword [p_failed], 1
    jmp modified
.exists:
    cmp qword [r14 + M.yes], 0
    je .unknown
    xor eax, eax
    cmp qword [r15 + VAL.len], 0
    je .choose
    mov rdi, [r15 + VAL.ptr]
    mov rsi, [r15 + VAL.len]
    lea rdx, [s_null]
    mov ecx, s_null_len
    call mem_eq
    xor eax, 1
.choose:
    CHOOSE
    jmp modified
.test:
    ; =x equals, $x begins with, ^x ends with, ~x contains
    cmp qword [r14 + M.yes], 0
    je .unknown
    cmp r13, 1
    je .unknown
    mov r8, [r15 + VAL.ptr]
    mov r9, [r15 + VAL.len]
    lea r10, [r12 + 1]              ; what is looked for
    lea r11, [r13 - 1]
    xor eax, eax
    cmp r11, r9
    ja .choose
    mov dl, [r12]
    xor ecx, ecx                    ; where it is tried
    cmp dl, '^'
    jne .from
    mov rcx, r9
    sub rcx, r11
.from:
    cmp dl, '='
    jne .try
    cmp r9, r11
    jne .choose
.try:
    xor esi, esi                    ; characters that agree
.compare:
    cmp rsi, r11
    jae .holds
    lea rdi, [r8 + rcx]
    movzx eax, byte [rdi + rsi]
    lea edi, [rax - 'A']
    cmp edi, 25
    ja .compared
    or eax, 32
.compared:
    cmp al, [r10 + rsi]
    jne .differs
    inc rsi
    jmp .compare
.differs:
    xor eax, eax
    cmp dl, '~'
    jne .choose
    inc rcx
    lea rsi, [rcx + r11]
    cmp rsi, r9
    jbe .try
    jmp .choose
.holds:
    mov eax, 1
    jmp .choose

; next_code_point(r12) -> eax, r12 advanced          (valid UTF-8)
next_code_point:
    movzx eax, byte [r12]
    inc r12
    cmp al, 0x80
    jb .out
    mov ecx, 1
    mov edx, eax
    and eax, 0x1f
    cmp dl, 0xe0
    jb .more
    mov ecx, 2
    and eax, 0x0f
    cmp dl, 0xf0
    jb .more
    mov ecx, 3
    and eax, 0x07
.more:
    movzx edx, byte [r12]
    inc r12
    and edx, 0x3f
    shl eax, 6
    or eax, edx
    dec ecx
    jnz .more
.out:
    ret

; put_hex(eax): lower case, no padding, to the builder in rbx
put_hex:
    mov esi, eax
    mov ecx, 16
    ; fall through
; put_radix(esi/rsi = value, ecx = radix) to the builder in rbx
put_radix:
    sub rsp, 72
    mov rax, rsi
    mov r8d, ecx
    mov r9d, 72
.digit:
    xor edx, edx
    div r8
    add dl, '0'
    cmp dl, '9'
    jbe .store
    add dl, 'a' - '0' - 10
.store:
    dec r9
    mov [rsp + r9], dl
    test rax, rax
    jnz .digit
    mov rdi, rbx
    lea rsi, [rsp + r9]
    mov edx, 72
    sub rdx, r9
    call sb_put
    add rsp, 72
    ret

; digits_value(ptr, len) -> rax | -1: Number() of a comparison's right side
digits_value:
    xor eax, eax
    xor ecx, ecx
.next:
    cmp rcx, rsi
    jae .out
    movzx edx, byte [rdi + rcx]
    sub edx, '0'
    cmp edx, 9
    ja .no
    imul rax, rax, 10
    jo .no
    add rax, rdx
    inc rcx
    jmp .next
.no:
    mov rax, -1
.out:
    ret

number_modifier:
    mov rdi, [r15 + VAL.ptr]
    mov rsi, [r15 + VAL.len]
    call digits_value
    mov r15, rax                    ; the number (none of ours is negative)
    MOD m_comma, .comma
    MOD m_hex, .hex
    MOD m_octal, .octal
    MOD m_binary, .binary
    MOD m_bytes, .bytes
    MOD m_string, .string
    test r13, r13
    jz .unknown
    ; comparisons: r8 = which, rcx = the operator's length
    mov al, [r12]
    xor ecx, ecx
    cmp al, '>'
    je .greater
    cmp al, '<'
    je .less
    cmp al, '='
    jne .unknown
    mov r8d, 2
    mov ecx, 1
    jmp .operand
.greater:
    mov r8d, 1
    mov ecx, 1
    jmp .or_equal
.less:
    mov r8d, 4
    mov ecx, 1
.or_equal:
    cmp r13, 2
    jb .operand
    cmp byte [r12 + 1], '='
    jne .operand
    dec r8d                         ; ">=" is 0, "<=" is 3
    mov ecx, 2
.operand:
    cmp qword [r14 + M.yes], 0
    je .unknown
    push r8
    push r8
    lea rdi, [r12 + rcx]
    mov rsi, r13
    sub rsi, rcx
    call digits_value
    pop r8
    pop r8
    cmp rax, -1
    je .unknown
    xor edx, edx
    cmp r15, rax
    jne .ordered
    cmp r8d, 0
    je .yes
    cmp r8d, 2
    je .yes
    cmp r8d, 3
    je .yes
    jmp .compared
.ordered:
    jl .below
    cmp r8d, 1
    jbe .yes
    jmp .compared
.below:
    cmp r8d, 3
    jae .yes
    jmp .compared
.yes:
    mov edx, 1
.compared:
    mov eax, edx
    CHOOSE
    jmp modified
.unknown:
    lea rsi, [u_int]
    mov edx, u_int_len
    jmp unknown
.string:
    mov rdi, rbx
    mov rsi, r15
    call sb_put_u64
    jmp modified
.hex:
    mov ecx, 16
    jmp .radix
.octal:
    mov ecx, 8
    jmp .radix
.binary:
    mov ecx, 2
.radix:
    mov rsi, r15
    call put_radix
    jmp modified
.comma:
    mov edi, 64
    call ralloc
    mov r12, rax
    mov rdi, rax
    mov rsi, r15
    extern fmt_u64
    call fmt_u64
    sub rax, r12
    mov r13, rax                    ; digits
    xor r14d, r14d
    mov rdi, rbx
.group:
    cmp r14, r13
    jae modified
    test r14, r14
    jz .digit
    mov rax, r13
    sub rax, r14
    xor edx, edx
    mov ecx, 3
    div rcx
    test rdx, rdx
    jnz .digit
    mov esi, ','
    call sb_putc
.digit:
    movzx esi, byte [r12 + r14]
    call sb_putc
    inc r14
    jmp .group
.bytes:
    ; the "bytes" package: 1024s, two decimals without trailing zeros
    mov rax, r15
    xor r12d, r12d                  ; unit
    mov r13d, 1                     ; its size
.scale:
    cmp r12d, 5
    jae .scaled
    mov rcx, r13
    shl rcx, 10
    cmp r15, rcx
    jb .scaled
    mov r13, rcx
    inc r12d
    jmp .scale
.scaled:
    mov eax, 100
    mul r15                         ; hundredths, rounded
    mov rcx, r13
    shr rcx, 1
    add rax, rcx
    adc rdx, 0
    div r13
    xor edx, edx
    mov ecx, 100
    div rcx
    mov r14, rdx                    ; the decimals
    mov rdi, rbx
    mov rsi, rax
    call sb_put_u64
    test r14, r14
    jz .unit
    mov esi, '.'
    call sb_putc
    mov rax, r14
    xor edx, edx
    mov ecx, 10
    div rcx
    mov r14, rdx
    lea esi, [rax + '0']
    call sb_putc
    test r14, r14
    jz .unit
    lea esi, [r14 + '0']
    call sb_putc
.unit:
    mov eax, r12d
    shl eax, 4
    lea rcx, [byte_units]
    mov rsi, [rcx + rax]
    mov rdx, [rcx + rax + 8]
    call sb_put
    jmp modified

; ------------------------------------------------------------------- dates ---

; PAD value, width: decimal to the builder in rbx
%macro PAD 2
    mov rdi, rbx
    mov rsi, %1
    mov edx, %2
    call sb_put_pad
%endmacro

%macro CHAR 1
    mov rdi, rbx
    mov esi, %1
    call sb_putc
%endmacro

date_modifier:
    MOD m_exists, .exists
    MOD m_iso, .iso
    sub rsp, DT_size + 8            ; 64 + 8 keeps the stack even
    mov rdi, [r15 + VAL.ptr]
    mov rsi, [r15 + VAL.len]
    call parse_iso_date
    test rax, rax
    js .unknown_pop
    xor edx, edx
    mov ecx, 1000
    div rcx
    mov r15, rax                    ; seconds
    mov rdi, rax
    mov rsi, rsp
    call time_civil
    MOD m_locale, .locale
    MOD m_time, .time
    MOD m_date, .date
    MOD m_unix, .unix
    MOD m_utc, .utc
    MOD m_year, .year
    MOD m_month, .month
    MOD m_day, .day
    MOD m_hour, .hour
    MOD m_minute, .minute
    MOD m_second, .second
    MOD m_string, .string
    MOD m_ampm, .ampm
.unknown_pop:
    add rsp, DT_size + 8
.unknown:
    lea rsi, [u_date]
    mov edx, u_date_len
    jmp unknown
.exists:
    cmp qword [r14 + M.yes], 0
    je .unknown
    mov eax, 1
    CHOOSE
    jmp modified
.iso:
    mov rdi, rbx
    mov rsi, [r15 + VAL.ptr]
    mov rdx, [r15 + VAL.len]
    call sb_put
    jmp modified
.done:
    add rsp, DT_size + 8
    jmp modified
.unix:
    mov rdi, rbx
    mov rsi, r15
    call sb_put_u64
    jmp .done
.utc:
    mov rdi, rbx
    mov rsi, r15
    call time_fmt_http
    jmp .done
.year:
    mov rdi, rbx
    mov rsi, [rsp + DT.year]
    call sb_put_u64
    jmp .done
.month:
    mov rdi, rbx
    mov rsi, [rsp + DT.month]
    call sb_put_u64
    jmp .done
.day:
    mov rdi, rbx
    mov rsi, [rsp + DT.day]
    call sb_put_u64
    jmp .done
.hour:
    mov rdi, rbx
    mov rsi, [rsp + DT.hour]
    call sb_put_u64
    jmp .done
.minute:
    mov rdi, rbx
    mov rsi, [rsp + DT.min]
    call sb_put_u64
    jmp .done
.second:
    mov rdi, rbx
    mov rsi, [rsp + DT.sec]
    call sb_put_u64
    jmp .done
.ampm:
    mov rdi, rbx
    lea rsi, [s_am]
    mov edx, s_am_len
    cmp qword [rsp + DT.hour], 12
    jb .half
    lea rsi, [s_pm]
.half:
    call sb_put
    jmp .done
.date:
    ; 12/25/2026
    mov rdi, rbx
    mov rsi, [rsp + DT.month]
    call sb_put_u64
    CHAR '/'
    mov rsi, [rsp + DT.day]
    call sb_put_u64
    CHAR '/'
    mov rsi, [rsp + DT.year]
    call sb_put_u64
    jmp .done
.locale:
    mov rdi, rbx
    mov rsi, [rsp + DT.month]
    call sb_put_u64
    CHAR '/'
    mov rsi, [rsp + DT.day]
    call sb_put_u64
    CHAR '/'
    mov rsi, [rsp + DT.year]
    call sb_put_u64
    CHAR ','
    CHAR ' '
.time:
    ; 1:02:03 PM
    mov rax, [rsp + DT.hour]
    xor edx, edx
    mov ecx, 12
    div rcx
    test rdx, rdx
    mov eax, 12
    cmovz rdx, rax
    mov rdi, rbx
    mov rsi, rdx
    call sb_put_u64
    CHAR ':'
    PAD [rsp + DT.min], 2
    CHAR ':'
    PAD [rsp + DT.sec], 2
    CHAR ' '
    mov eax, 'A'
    mov ecx, 'P'
    cmp qword [rsp + DT.hour], 12
    cmovae eax, ecx
    mov rdi, rbx
    mov esi, eax
    call sb_putc
    CHAR 'M'
    jmp .done
.string:
    ; Fri Dec 25 2026 00:01:22 GMT+0000 (Coordinated Universal Time)
    mov rax, [rsp + DT.wday]
    lea rax, [rax + rax * 2]
    lea rsi, [days_text]
    add rsi, rax
    mov rdi, rbx
    mov edx, 3
    call sb_put
    CHAR ' '
    mov rax, [rsp + DT.month]
    lea rax, [rax + rax * 2]
    lea rsi, [months_text - 3]
    add rsi, rax
    mov rdi, rbx
    mov edx, 3
    call sb_put
    CHAR ' '
    PAD [rsp + DT.day], 2
    CHAR ' '
    PAD [rsp + DT.year], 4
    CHAR ' '
    PAD [rsp + DT.hour], 2
    CHAR ':'
    PAD [rsp + DT.min], 2
    CHAR ':'
    PAD [rsp + DT.sec], 2
    PUT s_gmt
    jmp .done

; ----------------------------------------------------------- JSON, indented ---

; pretty(sb, ptr, len): compact JSON as JSON.stringify(value, null, 2) has it
pretty:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    lea r13, [rsi + rdx]
    xor r14d, r14d                  ; depth
    xor r15d, r15d                  ; inside a string
.next:
    cmp r12, r13
    jae .done
    movzx esi, byte [r12]
    inc r12
    mov rdi, rbx
    test r15d, r15d
    jz .outside
    cmp esi, '\'
    jne .not_escape
    call sb_putc
    movzx esi, byte [r12]
    inc r12
    jmp .emit
.not_escape:
    cmp esi, '"'
    jne .emit
    xor r15d, r15d
    jmp .emit
.outside:
    cmp esi, '"'
    jne .not_quote
    mov r15d, 1
    jmp .emit
.not_quote:
    cmp esi, '{'
    je .open
    cmp esi, '['
    je .open
    cmp esi, '}'
    je .close
    cmp esi, ']'
    je .close
    cmp esi, ','
    je .comma
    cmp esi, ':'
    jne .emit
    call sb_putc
    mov esi, ' '
.emit:
    call sb_putc
    jmp .next
.open:
    call sb_putc
    cmp r12, r13
    jae .next
    movzx eax, byte [r12]
    cmp al, '}'
    je .empty
    cmp al, ']'
    je .empty
    inc r14
    call .indent
    jmp .next
.empty:
    mov esi, eax
    inc r12
    jmp .emit
.close:
    push rsi
    push rsi
    dec r14
    call .indent
    pop rsi
    pop rsi
    jmp .emit
.comma:
    call sb_putc
    call .indent
    jmp .next
.indent:                            ; a new line at depth r14
    push rbp
    mov rdi, rbx
    mov esi, 10
    call sb_putc
    lea rbp, [r14 + r14]
.space:
    test rbp, rbp
    jz .indented
    mov esi, ' '
    call sb_putc
    dec rbp
    jmp .space
.indented:
    pop rbp
    ret
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
