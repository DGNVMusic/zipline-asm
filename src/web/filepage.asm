; The page of one file, /view/:id (src/client/ssr-view and pages/view/[id].tsx),
; rendered here: the metadata Discord and others read (OpenGraph, Twitter
; cards, oEmbed), the file's preview, and the owner's custom text.
;
; The text of a text file is written into the page, which counts a view, as the
; request upstream's page makes for it does. Everything else the browser loads
; from the raw route, which counts it there.

%include "macros.inc"
%include "structs.inc"
%include "syscalls.inc"
%include "db.inc"
%include "app.inc"
%include "http.inc"
%include "crypto.inc"

extern arena_init, arena_reset, req_arena, ralloc, sb_new, sb_put, sb_putc, html_escape
extern mem_eq, mem_eq_nocase, mem_copy, pct_encode, pct_decode, parse_u64
extern json_parse, json_get, json_escape, tmpl_begin, tmpl_render
extern db_exec, db_q, db_params, res_header, reply, reply_html, not_found, api_internal
extern query_get, http_header, request, st_return_https, st_files_route
extern find_file, sanitize_filename, count_view, data_path, ds_s3, ds_open_range
extern page_lang, i18n_get, i18n_table
extern html_sanitize, tex_render, md_render, hl_block
extern random_bytes, b64_encode

%define PAGE_ARENA  (192 << 20)     ; touched only as used
%define CONTENT_MAX (1 << 20)       ; of a text file, as upstream shows
%define TEX_MAX     (64 << 10)      ; larger files are only highlighted
%define MD_MAX      (256 << 10)
%define OUT_TOP     (64 << 10)      ; what one template expands to
%define LANG_ENTRY  (32 + 11 * 16)
%define NONCE_BYTES 18

%define ROW_NAME    1               ; of find_file
%define ROW_PASSWORD 3

%define KIND_OTHER  0
%define KIND_TEXT   1
%define KIND_IMAGE  2
%define KIND_VIDEO  3
%define KIND_AUDIO  4
%define KIND_CAST   5
%define KIND_PDF    6

%define F_ROW_GONE    0             ; the columns of sql_page
%define F_ROW_EXPIRED 1
%define F_ROW_CONTEXT 2

SQL sql_page, `WITH f AS (SELECT * FROM "File" WHERE "id" = $1), `, \
    `u AS (SELECT u.* FROM "User" u JOIN f ON u."id" = f."userId") `, \
    `SELECT (coalesce(f."maxViews", 0) > 0 AND f."views" >= f."maxViews")::text, (f."deletesAt" <= now())::text, `, \
    `json_build_object('file', json_build_object(`, FILE_FIELDS, `, 'userId', f."userId", `, \
    `'fileRequestId', f."fileRequestId", 'folder', (SELECT json_build_object('id', d."id", 'name', d."name", `, \
    `'public', d."public") FROM "Folder" d WHERE d."id" = f."folderId")), 'url', NULL, `, \
    `'user', (SELECT json_build_object('id', u."id", 'createdAt', `, TS_OPEN, `u."createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `u."updatedAt"`, TS_CLOSE, `, 'username', u."username", 'role', u."role", `, \
    `'view', `, VIEW_OF_U, `) FROM u), 'fileRequest', NULL, `, \
    `'metricsUser', (SELECT json_build_object(`, \
    `'files', (SELECT count(*) FROM "File" WHERE "userId" = u."id"), `, \
    `'urls', (SELECT count(*) FROM "Url" WHERE "userId" = u."id"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url" WHERE "userId" = u."id")) `, \
    `FROM u WHERE u."view"::text ILIKE '%metrics%'), `, \
    `'metricsZipline', (SELECT json_build_object(`, \
    `'files', (SELECT count(*) FROM "File"), 'urls', (SELECT count(*) FROM "Url"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url")) `, \
    `FROM u WHERE u."view"::text ILIKE '%metrics%'))::text FROM f`

section .rodata
code_json: incbin "assets/code.json"
code_json_len equ $ - code_json

LSTR k_file, "file"
LSTR k_user, "user"
LSTR k_view, "view"
LSTR k_name, "name"
LSTR k_type, "type"
LSTR k_size, "size"
LSTR k_original, "originalName"
LSTR k_mode, "discordPreviewMode"
LSTR k_thumbnail, "thumbnail"
LSTR k_path, "path"
LSTR k_tags, "tags"
LSTR k_color, "color"
LSTR k_folder, "folder"
LSTR k_id, "id"
LSTR k_public, "public"
LSTR k_ext, "ext"
LSTR k_enabled, "enabled"
LSTR k_align, "align"
LSTR k_mimetype, "showMimetype"
LSTR k_show_tags, "showTags"
LSTR k_show_folder, "showFolder"
LSTR k_content, "content"
LSTR k_embed, "embed"
LSTR k_media_only, "embedMediaOnly"
LSTR k_title, "embedTitle"
LSTR k_description, "embedDescription"
LSTR k_site, "embedSiteName"
LSTR k_colour, "embedColor"
LSTR k_scheme, "scheme"
LSTR k_url, "url"
LSTR k_format, "format"

LSTR v_true, "true"
LSTR v_https, "https"
LSTR v_none, "none"
LSTR v_components, "components"
LSTR v_right, "right"
LSTR v_center, "center"
LSTR v_left, "left"
LSTR v_tex, "tex"
LSTR v_katex, "katex"
LSTR v_md, "md"
LSTR v_KaTeX, "KaTeX"
LSTR v_Markdown, "Markdown"
LSTR v_pdf, "application/pdf"
LSTR v_cast_type, "application/x-asciicast"
LSTR v_cast, ".cast"
LSTR v_image, "image"
LSTR v_video, "video"
LSTR v_audio, "audio"
LSTR v_text, "text"
LSTR v_localhost, "localhost"
LSTR v_view_path, "/view/"
LSTR v_xml, "xml"

LSTR t_renderer, "{{renderer}}"
LSTR t_name, "{{name}}"

LSTR m_view_raw, "view:file.viewRaw"
LSTR m_download, "view:file.download"
LSTR m_view_folder, "view:file.viewFolder"
LSTR m_rendered, "file:render.renderedThrough"
LSTR m_can_render, "file:render.canRenderThrough"
LSTR m_show, "file:render.showRendered"
LSTR m_hide, "file:render.hideRendered"
LSTR m_katex_error, "file:render.katexError"
LSTR m_too_big, "file:preview.tooBig"
LSTR m_load_error, "file:preview.loadError"
LSTR m_click, "file:preview.clickToViewInNewTab"

LSTR t_plain, "text/plain; charset=utf-8"
LSTR t_json, "application/json+oembed; charset=utf-8"
LSTR h_cache, "cache-control"
LSTR v_nostore, "no-store"
LSTR h_nosniff, "x-content-type-options"
LSTR v_nosniff, "nosniff"
LSTR h_csp, "content-security-policy"
LSTR csp_head, "default-src 'none'; style-src 'self' 'unsafe-inline'; img-src * data:; media-src *; font-src * data:; script-src 'nonce-"
LSTR csp_tail, "'; connect-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'self'"
LSTR h_host, "host"
LSTR h_visitor, "cf-visitor"
LSTR h_proto, "x-forwarded-proto"

section .bss align=16
page_arena: resb ARENA_size
align 8
p_row:      resq 1              ; find_file's
p_token:    resq 2
p_context:  resq 2
ctx:        resq 1              ; the parsed context
file:       resq 1
view:       resq 1
page:       resq 1              ; the builder
lang:       resq 1
f_name:     resq 2
f_type:     resq 2
f_title:    resq 2              ; originalName, or the name
f_ext:      resq 2
f_size:     resq 1
f_kind:     resq 1
f_code:     resq 1
w_enabled:  resq 1
w_rich:     resq 1              ; the owner's title, description and so on
w_media:    resq 1              ; image, video and audio metadata
host_url:   resq 2
page_url:   resq 2
media_url:  resq 2
raw_url:    resq 2
save_url:   resq 2              ; ?download=true
content:    resq 2              ; of a text file
load_failed: resq 1
nonce:      resb 32
nonce_len:  resq 1
saved_arena: resq 1

section .text

; --------------------------------------------------------------- small things

; TO_PAGE "literal"...
%macro H 1+
    mov rdi, [page]
    SBL %1
%endmacro

; PUT ptr, len: onto the page as it is (memory operands or callee-saved)
%macro PUT 2
    mov rsi, %1
    mov rdx, %2
    mov rdi, [page]
    call sb_put
%endmacro

; ESC ptr, len: onto the page, escaped
%macro ESC 2
    mov rsi, %1
    mov rdx, %2
    mov rdi, [page]
    call html_escape
%endmacro

%macro MEMBER 2                 ; node, name -> rax = member | 0
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call json_get
%endmacro

%macro SAME 3                   ; ptr, len (both set first), literal -> eax
    mov rdi, %1
    mov rsi, %2
    lea rdx, [%3]
    mov ecx, %3_len
    call mem_eq
    test eax, eax
%endmacro

; text_of(node) -> rax, rdx = a string's text | 0, 0
text_of:
    xor eax, eax
    xor edx, edx
    test rdi, rdi
    jz .out
    cmp qword [rdi + JSON.type], J_STRING
    jne .out
    mov rax, [rdi + JSON.ptr]
    mov rdx, [rdi + JSON.len]
.out:
    ret

; %1 = a member of node as text
%macro TEXT 3                   ; node, name, destination pair
    MEMBER %1, %2
    mov rdi, rax
    call text_of
    mov [%3], rax
    mov [%3 + 8], rdx
%endmacro

; truthy(node) -> eax = 1 as JavaScript would see it
truthy:
    xor eax, eax
    test rdi, rdi
    jz .out
    mov rcx, [rdi + JSON.type]
    cmp rcx, J_TRUE
    je .yes
    cmp rcx, J_STRING
    jne .out
    cmp qword [rdi + JSON.len], 0
    je .out
.yes:
    mov eax, 1
.out:
    ret

%macro IS_TRUE 2                ; node, name -> eax, ZF
    MEMBER %1, %2
    mov rdi, rax
    call truthy
    test eax, eax
%endmacro

; taken(sb) -> rax, rdx = what it holds
%macro TAKEN 2                  ; builder register (not rcx), destination pair
    mov rcx, [%1 + SB.ptr]
    mov [%2], rcx
    mov rcx, [%1 + SB.len]
    mov [%2 + 8], rcx
%endmacro

; message(key, len) -> rax, rdx = its text in the reader's language
message:
    sub rsp, 8
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, [lang]
    mov rcx, -1
    call i18n_get
    add rsp, 8
    ret

%macro T 1                      ; a translation, escaped, onto the page
    lea rdi, [%1]
    mov esi, %1_len
    call message
    mov rsi, rax
    mov rdi, [page]
    call html_escape
%endmacro

; say_with(key, key_len, value, value_len): the translation with its one
; "{{..}}" replaced by value
say_with:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdx
    mov r15, rcx
    call message
    mov rbx, rax
    lea r12, [rax + rdx]        ; its end
    mov r13, rax
.find:
    lea rcx, [r13 + 2]
    cmp rcx, r12
    ja .none
    cmp word [r13], '{{'
    je .found
    inc r13
    jmp .find
.found:
    mov rsi, rbx
    mov rdx, r13
    sub rdx, rbx
    mov rdi, [page]
    call html_escape
    ESC r14, r15
.close:
    lea rcx, [r13 + 2]
    cmp rcx, r12
    ja .out
    cmp word [r13], '}}'
    je .after
    inc r13
    jmp .close
.after:
    add r13, 2
    mov rsi, r13
    mov rdx, r12
    sub rdx, r13
    mov rdi, [page]
    call html_escape
    jmp .out
.none:
    mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    mov rdi, [page]
    call html_escape
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro SAY_WITH 3               ; key, value ptr, value len
    lea rdi, [%1]
    mov esi, %1_len
    mov rdx, %2
    mov rcx, %3
    call say_with
%endmacro

; ------------------------------------------------------------------ addresses

; make_addresses(): host_url, page_url, media_url, raw_url and save_url
make_addresses:
    push rbx
    push r12
    push r13
    ; "https://" when a proxy says so, or the settings do
    xor r12d, r12d
    lea rdi, [h_visitor]
    mov esi, h_visitor_len
    call http_header
    test rax, rax
    jz .proto
    mov rsi, rax
    mov rcx, rdx
    mov rdi, [req_arena]
    mov rdx, rcx
    call json_parse
    test rax, rax
    js .proto
    MEMBER rax, k_scheme
    mov rdi, rax
    call text_of
    test rax, rax
    jz .proto
    SAME rax, rdx, v_https
    setnz r12b
    jnz .scheme
.proto:
    lea rdi, [h_proto]
    mov esi, h_proto_len
    call http_header
    test rax, rax
    jz .setting
    SAME rax, rdx, v_https
    jz .setting
    mov r12d, 1
    jmp .scheme
.setting:
    cmp qword [st_return_https], 0
    setne r12b
.scheme:
    lea rdi, [h_host]
    mov esi, h_host_len
    call http_header
    mov rbx, rax
    mov r13, rdx
    test rax, rax
    jz .nameless
    test rdx, rdx
    jnz .host
.nameless:
    lea rbx, [v_localhost]
    mov r13d, v_localhost_len
.host:
    lea rdi, [r13 + 16]
    call sb_new
    push rax
    push rax
    mov rdi, rax
    test r12d, r12d
    jz .plain
    SBL "https://"
    jmp .authority
.plain:
    SBL "http://"
.authority:
    mov rsi, rbx
    mov rdx, r13
    call sb_put
    pop rax
    pop rax
    TAKEN rax, host_url

    ; the address asked for, without its query
    mov r13, [request + REQ.path_len]
    mov rdi, [host_url + 8]
    lea rdi, [rdi + r13 + 8]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM [host_url], [host_url + 8]
    mov rsi, [request + REQ.target_ptr]
    mov rdx, r13
    call sb_put
    TAKEN rbx, page_url

    mov r13, [f_name + 8]
    imul r12, r13, 3
    add r12, [host_url + 8]
    add r12, [p_token + 8]
    add r12, 64

    mov rdi, r12
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM [host_url], [host_url + 8]
    SBL "/raw/"
    mov rsi, [f_name]
    mov rdx, [f_name + 8]
    call pct_encode
    TAKEN rbx, media_url

    mov rdi, r12
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "/raw/"
    mov rsi, [f_name]
    mov rdx, [f_name + 8]
    call pct_encode
    cmp qword [p_token + 8], 0
    je .raw_made
    SBL "?token="
    SBM [p_token], [p_token + 8]
.raw_made:
    TAKEN rbx, raw_url

    mov rdi, r12
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "/raw/"
    mov rsi, [f_name]
    mov rdx, [f_name + 8]
    call pct_encode
    SBL "?download=true"
    cmp qword [p_token + 8], 0
    je .save_made
    SBL "&token="
    SBM [p_token], [p_token + 8]
.save_made:
    TAKEN rbx, save_url
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- the file

; read_facts(): f_* and w_* from the context; eax = 0 when the owner is gone
read_facts:
    sub rsp, 8
    MEMBER [ctx], k_user
    test rax, rax
    jz .none
    cmp qword [rax + JSON.type], J_OBJECT
    jne .none
    MEMBER rax, k_view
    mov [view], rax
    MEMBER [ctx], k_file
    mov [file], rax

    TEXT [file], k_name, f_name
    TEXT [file], k_type, f_type
    TEXT [file], k_original, f_title
    cmp qword [f_title + 8], 0
    jne .titled
    mov rax, [f_name]
    mov [f_title], rax
    mov rax, [f_name + 8]
    mov [f_title + 8], rax
.titled:
    MEMBER [file], k_size
    mov qword [f_size], 0
    test rax, rax
    jz .sized
    cmp qword [rax + JSON.type], J_NUMBER
    jne .sized
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call parse_u64
    test rax, rax
    js .sized
    mov [f_size], rax
.sized:
    IS_TRUE [view], k_enabled
    mov [w_enabled], rax
    ; upstream: nothing for a file whose preview is "none", and a layout of
    ; components (not built here) instead of the rest
    mov qword [w_rich], 0
    mov qword [w_media], 0
    jz .embeds_done
    MEMBER [file], k_mode
    mov rdi, rax
    call text_of
    test rax, rax
    jz .mode_fine
    mov r8, rax
    mov r9, rdx
    SAME r8, r9, v_none
    jnz .embeds_done
    MEMBER [file], k_mode
    mov rdi, rax
    call text_of
    SAME rax, rdx, v_components
    jnz .embeds_done
.mode_fine:
    IS_TRUE [view], k_embed
    mov [w_rich], rax
    mov [w_media], rax
    jnz .embeds_done
    IS_TRUE [view], k_media_only
    mov [w_media], rax
.embeds_done:
    call extension
    call is_code
    mov [f_code], rax
    call kind_of
    mov [f_kind], rax
    mov eax, 1
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    ret

; extension(): f_ext = what follows the last dot of f_name, or all of it
extension:
    mov rax, [f_name]
    mov rdx, [f_name + 8]
    mov rcx, rdx
.back:
    test rcx, rcx
    jz .whole
    cmp byte [rax + rcx - 1], '.'
    je .found
    dec rcx
    jmp .back
.found:
    add rax, rcx
    sub rdx, rcx
.whole:
    mov [f_ext], rax
    mov [f_ext + 8], rdx
    ret

; is_code() -> rax = 1 when assets/code.json lists the extension
is_code:
    push rbx
    push r12
    push r13
    ; a name without a dot has no extension here
    mov rax, [f_ext + 8]
    cmp rax, [f_name + 8]
    je .no
    mov rdi, [req_arena]
    lea rsi, [code_json]
    mov edx, code_json_len
    call json_parse
    test rax, rax
    js .no
    mov rbx, [rax + JSON.child]
.next:
    test rbx, rbx
    jz .no
    MEMBER rbx, k_ext
    mov rdi, rax
    call text_of
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [f_ext]
    mov rcx, [f_ext + 8]
    call mem_eq_nocase
    test eax, eax
    jnz .yes
    mov rbx, [rbx + JSON.next]
    jmp .next
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; type_starts(prefix, len) -> eax = 1 when the MIME type begins with it and "/"
; or nothing else (type.split('/')[0])
type_is:
    mov rdx, rdi
    mov rcx, rsi
    xor eax, eax
    cmp [f_type + 8], rcx
    jb .out
    je .compare
    mov r8, [f_type]
    cmp byte [r8 + rcx], '/'
    jne .out
.compare:
    mov rdi, [f_type]
    mov rsi, rcx
    jmp mem_eq
.out:
    ret

%macro TYPE 2                   ; prefix, kind
    lea rdi, [%1]
    mov esi, %1_len
    call type_is
    mov ecx, %2
    test eax, eax
    jnz .is
%endmacro

; kind_of() -> rax = KIND_*
kind_of:
    sub rsp, 8
    mov ecx, KIND_TEXT
    cmp qword [f_code], 0
    jne .is
    TYPE v_video, KIND_VIDEO
    TYPE v_image, KIND_IMAGE
    TYPE v_audio, KIND_AUDIO
    TYPE v_text, KIND_TEXT
    SAME [f_type], [f_type + 8], v_cast_type
    mov ecx, KIND_CAST
    jnz .is
    mov rax, [f_name + 8]
    cmp rax, v_cast_len
    jb .pdf
    mov rdi, [f_name]
    lea rdi, [rdi + rax - v_cast_len]
    mov esi, v_cast_len
    lea rdx, [v_cast]
    mov ecx, v_cast_len
    call mem_eq
    mov ecx, KIND_CAST
    test eax, eax
    jnz .is
.pdf:
    SAME [f_type], [f_type + 8], v_pdf
    mov ecx, KIND_PDF
    jnz .is
    mov ecx, KIND_OTHER
.is:
    mov eax, ecx
    add rsp, 8
    ret

; load_content(): the text of the file into content, at most CONTENT_MAX
load_content:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov qword [load_failed], 0
    mov edi, CONTENT_MAX + 4096
    call ralloc
    mov r14, rax
    mov [content], rax
    xor r12d, r12d              ; read
    cmp qword [ds_s3], 0
    je .local
    cmp qword [f_size], 0
    je .done
    mov rdi, [f_name]
    mov rsi, [f_name + 8]
    xor edx, edx
    mov rcx, [f_size]
    mov eax, CONTENT_MAX
    cmp rcx, rax
    cmova rcx, rax
    call ds_open_range
    test rax, rax
    js .failed
    mov rbx, rax
    jmp .read
.local:
    mov rdi, [f_name]
    mov rsi, [f_name + 8]
    call data_path
    mov rsi, rax
    mov rdi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .failed
    mov rbx, rax
.read:
    cmp r12, CONTENT_MAX
    jae .close
    mov rdi, rbx
    lea rsi, [r14 + r12]
    mov edx, CONTENT_MAX
    sub rdx, r12
    SYSCALL SYS_read
    test rax, rax
    jle .close
    add r12, rax
    jmp .read
.close:
    mov rdi, rbx
    SYSCALL SYS_close
    cmp qword [f_size], CONTENT_MAX
    jbe .done
    lea rdi, [m_too_big]
    mov esi, m_too_big_len
    call message
    mov r13, rdx
    cmp r13, 2048
    ja .done
    mov rsi, rax
    lea rdi, [r14 + r12]
    mov rcx, r13
    rep movsb
    add r12, r13
.done:
    mov [content + 8], r12
    ; a byte order mark is not part of the text
    cmp r12, 3
    jb .out
    cmp word [r14], 0xbbef
    jne .out
    cmp byte [r14 + 2], 0xbf
    jne .out
    add qword [content], 3
    sub qword [content + 8], 3
    jmp .out
.failed:
    mov qword [load_failed], 1
    mov qword [content + 8], 0
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- the head

; expand(ptr, len) -> rax, rdx = the "{..}" template expanded; empty when it
; cannot be
expand:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov edi, OUT_TOP + 16
    call sb_new
    mov rbx, rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call tmpl_render
    mov rdx, [rbx + SB.len]
    test rax, rax
    jz .out
    xor edx, edx
.out:
    mov rax, [rbx + SB.ptr]
    pop r13
    pop r12
    pop rbx
    ret

; meta(prefix, len, value, len): one <meta ..="..." content="value">
meta:
    push r12
    push r13
    push r14
    mov r12, rdx
    mov r13, rcx
    mov r14, rsi
    mov rsi, rdi
    mov rdx, r14
    mov rdi, [page]
    call sb_put
    ESC r12, r13
    H `">\n`
    pop r14
    pop r13
    pop r12
    ret

; META "property", "og:title", value ptr, value len
%macro META 4
section .rodata
%%prefix: db '<meta ', %1, '="', %2, '" content="'
%%len equ $ - %%prefix
section .text
    mov rdx, %3
    mov rcx, %4
    lea rdi, [%%prefix]
    mov esi, %%len
    call meta
%endmacro

; a META with a fixed value
%macro FIXED 3
section .rodata
%%tag: db '<meta ', %1, '="', %2, '" content="', %3, '">', 10
%%len equ $ - %%tag
section .text
    mov rdi, [page]
    lea rsi, [%%tag]
    mov edx, %%len
    call sb_put
%endmacro

; rich(member, len, prefix, len): the owner's template for one value
rich:
    push r12
    push r13
    push r14
    mov r12, rdx
    mov r13, rcx
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, [view]
    call json_get
    mov rdi, rax
    call text_of
    test rdx, rdx
    jz .out
    mov rdi, rax
    mov rsi, rdx
    call expand
    mov rcx, rdx
    mov rdx, rax
    mov rdi, r12
    mov rsi, r13
    call meta
.out:
    pop r14
    pop r13
    pop r12
    ret

%macro RICH 3                   ; member, "property", "og:title"
section .rodata
%%prefix: db '<meta ', %2, '="', %3, '" content="'
%%len equ $ - %%prefix
section .text
    lea rdi, [%1]
    mov esi, %1_len
    lea rdx, [%%prefix]
    mov ecx, %%len
    call rich
%endmacro

; embed_tags(): what ssr-view/server.tsx puts in the head
embed_tags:
    push rbx
    push r12
    push r13
    mov rax, [w_rich]
    or rax, [w_media]
    jz .out
    cmp qword [w_rich], 0
    je .media
    RICH k_title, "property", "og:title"
    RICH k_description, "property", "og:description"
    RICH k_site, "property", "og:site_name"
    RICH k_colour, "property", "theme-color"

.media:
    cmp qword [w_media], 0
    je .other
    mov rdi, [f_type]
    mov rsi, [f_type + 8]
    mov edx, v_image_len
    lea rcx, [v_image]
    call starts
    jnz .video
    FIXED "property", "og:type", "image"
    META 'property', 'og:image" itemProp="image', [media_url], [media_url + 8]
    META "property", "og:url", [page_url], [page_url + 8]
    FIXED "property", "twitter:card", "summary_large_image"
    META "property", "twitter:image", [media_url], [media_url + 8]
    cmp qword [w_rich], 0
    je .other
    META "property", "twitter:title", [f_name], [f_name + 8]
    jmp .other
.video:
    mov rdi, [f_type]
    mov rsi, [f_type + 8]
    mov edx, v_video_len
    lea rcx, [v_video]
    call starts
    jnz .audio
    MEMBER [file], k_thumbnail
    test rax, rax
    jz .thumbless
    MEMBER rax, k_path
    mov rdi, rax
    call text_of
    test rdx, rdx
    jz .thumbless
    mov rbx, rax
    mov r12, rdx
    lea rdi, [r12 + r12 * 2]
    add rdi, [host_url + 8]
    add rdi, 16
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBM [host_url], [host_url + 8]
    SBL "/raw/"
    mov rsi, rbx
    mov rdx, r12
    call pct_encode
    META "property", "og:image", [r13 + SB.ptr], [r13 + SB.len]
.thumbless:
    FIXED "property", "og:type", "video.other"
    META "property", "og:url", [page_url], [page_url + 8]
    META "property", "og:video:url", [media_url], [media_url + 8]
    FIXED "property", "og:video:width", "1920"
    FIXED "property", "og:video:height", "1080"
    jmp .other
.audio:
    mov rdi, [f_type]
    mov rsi, [f_type + 8]
    mov edx, v_audio_len
    lea rcx, [v_audio]
    call starts
    jnz .other
    FIXED "name", "twitter:card", "player"
    META "name", "twitter:player", [media_url], [media_url + 8]
    META "name", "twitter:player:stream", [media_url], [media_url + 8]
    META "name", "twitter:player:stream:content_type", [f_type], [f_type + 8]
    cmp qword [w_rich], 0
    je .audio_sized
    META "name", "twitter:title", [f_name], [f_name + 8]
.audio_sized:
    FIXED "name", "twitter:player:width", "720"
    FIXED "name", "twitter:player:height", "480"
    FIXED "property", "og:type", "music.song"
    META "property", "og:url", [page_url], [page_url + 8]
    META "property", "og:audio", [media_url], [media_url + 8]
    META "property", "og:audio:secure_url", [media_url], [media_url + 8]
    META "property", "og:audio:type", [f_type], [f_type + 8]

.other:
    cmp qword [w_rich], 0
    je .out
    mov rdi, [f_type]
    mov rsi, [f_type + 8]
    mov edx, v_video_len
    lea rcx, [v_video]
    call starts
    jz .oembed
    mov rdi, [f_type]
    mov rsi, [f_type + 8]
    mov edx, v_image_len
    lea rcx, [v_image]
    call starts
    jz .oembed
    META "property", "og:url", [page_url], [page_url + 8]
.oembed:
    ; oEmbed, which upstream does not offer: the same texts
    H '<link rel="alternate" type="application/json+oembed" href="'
    ESC [host_url], [host_url + 8]
    mov r12, [page_url + 8]
    lea rdi, [r12 + r12 * 2 + 8]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    mov rsi, [page_url]
    mov rdx, r12
    call pct_encode             ; leaves nothing HTML would read
    H "/oembed?url="
    PUT [rbx + SB.ptr], [rbx + SB.len]
    H '" title="'
    ESC [f_title], [f_title + 8]
    H `">\n`
.out:
    pop r13
    pop r12
    pop rbx
    ret

; starts(ptr, len, n, prefix) -> ZF set when the text begins with the prefix
starts:
    sub rsp, 8
    cmp rsi, rdx
    jb .no
    mov rsi, rdx
    mov rax, rcx
    mov rcx, rdx
    mov rdx, rax
    call mem_eq
    xor eax, 1
    lea rsp, [rsp + 8]          ; keeps the flags
    ret
.no:
    mov eax, 1
    test eax, eax
    lea rsp, [rsp + 8]
    ret

; ------------------------------------------------------------------- the body

; user_content(): the owner's text for the page, sanitized
user_content:
    push rbx
    push r12
    push r13
    TEXT [view], k_content, p_context   ; (p_context is free by now)
    cmp qword [p_context + 8], 0
    je .out
    ; "{link.*}" in it are the file's addresses
    call content_context
    test rax, rax
    jz .out
    mov rdi, rax
    call tmpl_begin
    mov rdi, [p_context]
    mov rsi, [p_context + 8]
    call expand
    mov r12, rax
    mov r13, rdx
    test rdx, rdx
    jz .restore
    H '<div class="user-content align-'
    MEMBER [view], k_align
    mov rdi, rax
    call text_of
    mov rbx, rax
    mov [p_context], rax
    mov [p_context + 8], rdx
    SAME [p_context], [p_context + 8], v_center
    jnz .center
    SAME [p_context], [p_context + 8], v_right
    jnz .right
    H "left"
    jmp .open
.center:
    H "center"
    jmp .open
.right:
    H "right"
.open:
    H '">'
    mov rdi, [page]
    mov rsi, r12
    mov rdx, r13
    mov rcx, [f_code]
    call html_sanitize
    H `</div>\n`
.restore:
    mov rdi, [ctx]
    call tmpl_begin
.out:
    pop r13
    pop r12
    pop rbx
    ret

; content_context() -> rax = the context parsed again with "link" | 0
; The owner's text may name the file's addresses; embed texts may not.
content_context:
    push rbx
    push r12
    push r13
    ; host + files route + name, and host + /raw/ + name
    mov rbx, [saved_context + 8]
    mov rdi, rbx
    imul rax, [f_name + 8], 8
    lea rdi, [rdi + rax]
    mov rax, [host_url + 8]
    lea rdi, [rdi + rax * 4 + 256]
    call sb_new
    mov r12, rax
    mov rdi, rax
    mov rsi, [saved_context]
    lea rdx, [rbx - 1]          ; without the closing brace
    call sb_put
    SBL ',"link":{"returned":"'
    ; the route's address of the file
    mov r13, [f_name + 8]
    mov rax, [host_url + 8]
    imul rcx, r13, 3
    lea rdi, [rax + rcx + 512]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM [host_url], [host_url + 8]
    mov rsi, [st_files_route]
    mov rdx, [st_files_route + 8]
    cmp rdx, 1
    jne .route
    cmp byte [rsi], '/'
    je .slash
.route:
    call sb_put
.slash:
    SBL "/"
    mov rsi, [f_name]
    mov rdx, [f_name + 8]
    call pct_encode
    mov rdi, r12
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call json_escape
    SBL '","raw":"'
    mov rsi, [media_url]
    mov rdx, [media_url + 8]
    call json_escape
    SBL '"}}'
    cmp qword [r12 + SB.overflow], 0
    jne .failed
    mov rdi, [req_arena]
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call json_parse
    test rax, rax
    jns .out
.failed:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; render_switch(renderer, len): the box that offers the source instead
render_switch:
    push r12
    push r13
    sub rsp, 8
    mov r12, rdi
    mov r13, rsi
    H '<div class="render"><input type="checkbox" class="render-switch" id="render-switch"><div class="render-alert"><span><span class="off">'
    SAY_WITH m_rendered, r12, r13
    H '</span><span class="on">'
    SAY_WITH m_can_render, r12, r13
    H '</span></span><label class="button" for="render-switch"><span class="off">'
    T m_hide
    H '</span><span class="on">'
    T m_show
    H '</span></label></div>'
    add rsp, 8
    pop r13
    pop r12
    ret

; highlight(): the source as it is
highlight:
    mov rdi, [page]
    mov rsi, [content]
    mov rdx, [content + 8]
    mov rcx, [f_ext]
    mov r8, [f_ext + 8]
    jmp hl_block

; text_preview(): a text file, rendered by what its extension says
text_preview:
    push rbx
    push r12
    push r13
    H '<div class="text">'
    cmp qword [load_failed], 0
    je .loaded
    H '<p class="error">'
    T m_load_error
    H '</p>'
    jmp .out
.loaded:
    mov rdi, [f_ext]
    mov rsi, [f_ext + 8]
    lea rdx, [v_tex]
    mov ecx, v_tex_len
    call mem_eq_nocase
    test eax, eax
    jnz .tex
    mov rdi, [f_ext]
    mov rsi, [f_ext + 8]
    lea rdx, [v_katex]
    mov ecx, v_katex_len
    call mem_eq_nocase
    test eax, eax
    jnz .tex
    mov rdi, [f_ext]
    mov rsi, [f_ext + 8]
    lea rdx, [v_md]
    mov ecx, v_md_len
    call mem_eq_nocase
    test eax, eax
    jnz .markdown
.source:
    call highlight
    jmp .out

.tex:
    cmp qword [content + 8], TEX_MAX
    ja .source
    lea rdi, [v_KaTeX]
    mov esi, v_KaTeX_len
    call render_switch
    H '<div class="rendered tex">'
    mov rax, [page]
    mov rbx, [rax + SB.len]
    mov rdi, rax
    mov rsi, [content]
    mov rdx, [content + 8]
    call tex_render
    test rax, rax
    jz .rendered
    ; what was written of it goes; the message is shown instead
    mov r12, rax
    mov r13, rdx
    push rcx
    push r8
    mov rax, [page]
    mov [rax + SB.len], rbx
    H '<p class="error">'
    T m_katex_error
    H ": "
    ESC r12, r13
    pop r13
    pop r12
    test r13, r13
    jz .explained
    H " \"
    ESC r12, r13
.explained:
    H "</p>"
    jmp .rendered

.markdown:
    cmp qword [content + 8], MD_MAX
    ja .source
    lea rdi, [v_Markdown]
    mov esi, v_Markdown_len
    call render_switch
    H '<div class="rendered markdown">'
    mov rdi, [page]
    mov rsi, [content]
    mov rdx, [content + 8]
    call md_render
.rendered:
    H '</div><div class="source">'
    call highlight
    H '</div></div>'
.out:
    H `</div>\n`
    pop r13
    pop r12
    pop rbx
    ret

; preview(): DashboardFileType
preview:
    sub rsp, 8
    H '<div class="preview">'
    mov rax, [f_kind]
    cmp rax, KIND_TEXT
    je .text
    cmp rax, KIND_IMAGE
    je .image
    cmp rax, KIND_VIDEO
    je .video
    cmp rax, KIND_AUDIO
    je .audio
    cmp rax, KIND_CAST
    je .cast
    cmp rax, KIND_PDF
    je .pdf
    H '<p><a href="'
    ESC [raw_url], [raw_url + 8]
    H '" target="_blank" rel="noopener">'
    SAY_WITH m_click, [f_name], [f_name + 8]
    H "</a></p>"
    jmp .out
.text:
    call text_preview
    jmp .out
.image:
    H '<img src="'
    ESC [raw_url], [raw_url + 8]
    H '" alt="'
    ESC [f_name], [f_name + 8]
    H '">'
    jmp .out
.video:
    H '<video controls autoplay playsinline src="'
    ESC [raw_url], [raw_url + 8]
    H '"></video>'
    jmp .out
.audio:
    H '<audio controls autoplay src="'
    ESC [raw_url], [raw_url + 8]
    H '"></audio>'
    jmp .out
.cast:
    H '<div class="cast" data-src="'
    ESC [raw_url], [raw_url + 8]
    H '"></div>'
    jmp .out
.pdf:
    H '<iframe src="'
    ESC [raw_url], [raw_url + 8]
    H '#view=FitH" title="'
    ESC [f_name], [f_name + 8]
    H '"></iframe>'
.out:
    H `</div>\n`
    add rsp, 8
    ret

; tag_pills(): the file's tags
tag_pills:
    push rbx
    push r12
    push r13
    MEMBER [file], k_tags
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_ARRAY
    jne .out
    mov rbx, [rax + JSON.child]
.next:
    test rbx, rbx
    jz .out
    H '<span class="pill"'
    MEMBER rbx, k_color
    mov rdi, rax
    call text_of
    mov r12, rax
    mov r13, rdx
    call is_colour
    test eax, eax
    jz .named
    H ' style="border-color:'
    PUT r12, r13
    H '"'
.named:
    H ">"
    MEMBER rbx, k_name
    mov rdi, rax
    call text_of
    mov r12, rax
    mov r13, rdx
    ESC r12, r13
    H "</span>"
    mov rbx, [rbx + JSON.next]
    jmp .next
.out:
    pop r13
    pop r12
    pop rbx
    ret

; is_colour(rax = ptr, rdx = len) -> eax = 1 for "#" and hex digits
is_colour:
    xor ecx, ecx
    cmp rdx, 4
    jb .no
    cmp rdx, 9
    ja .no
    cmp byte [rax], '#'
    jne .no
    mov ecx, 1
.next:
    cmp rcx, rdx
    jae .yes
    movzx r8d, byte [rax + rcx]
    inc rcx
    lea r9d, [r8 - '0']
    cmp r9d, 10
    jb .next
    or r8d, 0x20
    sub r8d, 'a'
    cmp r8d, 6
    jb .next
.no:
    xor eax, eax
    ret
.yes:
    mov eax, 1
    ret

; folder_link(): the file's folder, a link when it is public
folder_link:
    push rbx
    push r12
    push r13
    MEMBER [file], k_folder
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_OBJECT
    jne .out
    mov rbx, rax
    IS_TRUE rbx, k_public
    jz .private
    H '<a href="/folder/'
    MEMBER rbx, k_id
    mov rdi, rax
    call text_of
    mov r12, rax
    mov r13, rdx
    ESC r12, r13
    H '" target="_blank" rel="noopener" title="'
    T m_view_folder
    H '">'
    call .name
    H "</a>"
    jmp .out
.private:
    H '<span class="muted">'
    call .name
    H "</span>"
.out:
    pop r13
    pop r12
    pop rbx
    ret
.name:
    sub rsp, 8
    MEMBER rbx, k_name
    mov rdi, rax
    call text_of
    mov r12, rax
    mov r13, rdx
    ESC r12, r13
    add rsp, 8
    ret

; download_link(): "Download file"
download_link:
    sub rsp, 8
    H '<a class="button" href="'
    ESC [save_url], [save_url + 8]
    H '" target="_blank" rel="noopener">'
    T m_download
    H "</a>"
    add rsp, 8
    ret

; code_body(): a source file fills the page
code_body:
    sub rsp, 8
    H '<header class="codebar"><span class="muted">'
    ESC [f_title], [f_title + 8]
    H '</span><span class="row">'
    call download_link
    H `</span></header>\n`
    MEMBER [view], k_content
    mov rdi, rax
    call truthy
    test eax, eax
    jz .source
    H '<details class="details"><summary aria-label="Details">&#9432;</summary><div class="card">'
    call user_content
    H `</div></details>\n`
.source:
    H '<main class="code-view">'
    call preview
    H `</main>\n`
    add rsp, 8
    ret

; card_body(): any other file
card_body:
    sub rsp, 8
    H '<main class="view-card"><section class="card"><div class="head"><div class="about"><h1>'
    ESC [f_title], [f_title + 8]
    H "</h1>"
    IS_TRUE [view], k_show_tags
    jz .folder
    call tag_pills
.folder:
    IS_TRUE [view], k_show_folder
    jz .mimetype
    call folder_link
.mimetype:
    IS_TRUE [view], k_mimetype
    jz .actions
    H '<span class="muted">'
    ESC [f_type], [f_type + 8]
    H "</span>"
.actions:
    H '</div><span class="row"><a class="button" href="'
    ESC [raw_url], [raw_url + 8]
    H '" target="_blank" rel="noopener">'
    T m_view_raw
    H "</a>"
    call download_link
    H `</span></div>\n`
    call preview
    call user_content
    H `</section></main>\n`
    add rsp, 8
    ret

; --------------------------------------------------------------- the request

; lookup_page(row) -> rax = 0 with the context in saved_context | 410 gone
;   | 411 expired | 404 | 500
section .bss align=8
saved_context: resq 2
section .text

lookup_page:
    push rbx
    push r12
    push r13
    mov rax, rdi
    mov rcx, [rax + ROW_CELLS]          ; the id
    mov r8, [rax + ROW_CELLS + 8]
    DBP 0, rcx, r8
    DBCALL db_exec, sql_page, 1
    test rax, rax
    jnz .broken
    cmp qword [db_q + PGQ.nrows], 1
    jne .missing
    mov rbx, [db_q + PGQ.first]
    mov rdi, [rbx + ROW_CELLS + F_ROW_GONE * CELL_SIZE]
    mov rsi, [rbx + ROW_CELLS + F_ROW_GONE * CELL_SIZE + 8]
    SAME rdi, rsi, v_true
    jz .kept
    mov eax, 410
    jmp .out
.kept:
    mov r12, [rbx + ROW_CELLS + F_ROW_EXPIRED * CELL_SIZE]
    mov r13, [rbx + ROW_CELLS + F_ROW_EXPIRED * CELL_SIZE + 8]
    test r12, r12
    jz .live
    SAME r12, r13, v_true
    jz .live
    mov eax, 411
    jmp .out
.live:
    mov rsi, [rbx + ROW_CELLS + F_ROW_CONTEXT * CELL_SIZE]
    mov rdx, [rbx + ROW_CELLS + F_ROW_CONTEXT * CELL_SIZE + 8]
    mov [saved_context], rsi
    mov [saved_context + 8], rdx
    mov rdi, [req_arena]
    call json_parse
    test rax, rax
    js .broken
    mov [ctx], rax
    xor eax, eax
    jmp .out
.missing:
    mov eax, 404
    jmp .out
.broken:
    mov eax, 500
.out:
    pop r13
    pop r12
    pop rbx
    ret

; refuse(status from lookup_page): upstream answers a spent or expired file
; with its not-found page
refuse:
    cmp eax, 500
    je api_internal
    jmp not_found

; page_gate(row) -> rax = 0, or 1 when the file has no page and the reply is
; made: asked before a password is, as upstream does
FUNC page_gate
    sub rsp, 8
    call lookup_page
    test eax, eax
    jz .out
    call refuse
    mov eax, 1
.out:
    add rsp, 8
    ret

; private_headers(): not to be cached or sniffed
private_headers:
    sub rsp, 8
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
    add rsp, 8
    ret

; policy(): the CSP, with this page's nonce for its one script
policy:
    push rbx
    sub rsp, 32
    mov rdi, rsp
    mov esi, NONCE_BYTES
    call random_bytes
    lea rdi, [nonce]
    mov rsi, rsp
    mov edx, NONCE_BYTES
    mov ecx, B64_NOPAD
    call b64_encode
    mov [nonce_len], rax
    mov edi, 512
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM csp_head, csp_head_len
    lea rsi, [nonce]
    mov rdx, [nonce_len]
    call sb_put
    SBM csp_tail, csp_tail_len
    lea rdi, [h_csp]
    mov esi, h_csp_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call res_header
    add rsp, 32
    pop rbx
    ret

; file_page(row, token, token_len): reply with the page of find_file's row,
; which the caller may view; the token is the one that opened it (len 0: none)
FUNC file_page
    push rbx
    push r12
    push r13
    mov [p_row], rdi
    mov [p_token], rsi
    mov [p_token + 8], rdx
    call lookup_page
    test eax, eax
    jz .found
    call refuse
    jmp .out
.found:
    call read_facts
    test eax, eax
    jnz .owned
    call not_found
    jmp .out
.owned:
    call make_addresses
    call page_lang
    mov [lang], rax
    mov rdi, [ctx]
    call tmpl_begin

    ; the page is built in memory of its own, which can be large
    cmp qword [page_arena + ARENA.base], 0
    jne .reset
    lea rdi, [page_arena]
    mov esi, PAGE_ARENA
    call arena_init
    test rax, rax
    jnz .broken
.reset:
    lea rdi, [page_arena]
    call arena_reset
    mov rax, [req_arena]
    mov [saved_arena], rax
    lea rax, [page_arena]
    mov [req_arena], rax

    mov qword [content + 8], 0
    cmp qword [f_kind], KIND_TEXT
    jne .build
    mov rdi, [p_row]
    xor esi, esi
    call count_view
    test rax, rax
    js .broken_restore
    jnz .counted
    mov rax, [saved_arena]
    mov [req_arena], rax
    mov eax, 410
    call refuse
    jmp .out
.counted:
    call load_content
.build:
    ; highlighting can grow text many times over
    mov rdi, [content + 8]
    imul rdi, rdi, 40
    add rdi, 1 << 20
    call sb_new
    mov [page], rax

    H `<!doctype html>\n<html lang="`
    imul rax, [lang], LANG_ENTRY
    lea rcx, [i18n_table]
    mov r12, [rcx + rax]
    mov r13, [rcx + rax + 8]
    PUT r12, r13
    H `">\n<head>\n<meta charset="utf-8">\n<meta name="viewport" content="width=device-width,initial-scale=1">\n<meta name="robots" content="noindex,nofollow">\n`
    call embed_tags
    H "<title>"
    ESC [f_title], [f_title + 8]
    H `</title>\n<link rel="stylesheet" href="/assets/theme.css">\n<link rel="stylesheet" href="/assets/app.css">\n<link rel="stylesheet" href="/assets/view.css">\n<link rel="icon" href="/favicon.ico">\n</head>\n<body class="view">\n`
    cmp qword [f_code], 0
    je .card
    call code_body
    jmp .scripted
.card:
    call card_body
.scripted:
    call private_headers
    call policy
    H '<script nonce="'
    lea r12, [nonce]
    mov r13, [nonce_len]
    PUT r12, r13
    H `" src="/assets/view.js" defer></script>\n</body>\n</html>\n`

    mov rax, [page]
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    mov rcx, [saved_arena]
    mov [req_arena], rcx
    mov edi, 200
    call reply_html
    jmp .out
.broken_restore:
    mov rax, [saved_arena]
    mov [req_arena], rax
.broken:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------------- oEmbed

; GET /oembed?url=<a file's page>: the texts the page's metadata holds. The
; same files have one as link to it.
FUNC oembed
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [k_format]
    mov esi, k_format_len
    call query_get
    test rax, rax
    jz .json
    SAME rax, rdx, v_xml
    jz .json
    mov edi, 501
    lea rsi, [t_plain]
    mov edx, t_plain_len
    lea rcx, [v_xml]
    xor r8d, r8d
    call reply
    jmp .out
.json:
    lea rdi, [k_url]
    mov esi, k_url_len
    call query_get
    test rax, rax
    jz .missing
    mov r12, rax
    lea r13, [rax + rdx]
    ; the name follows "/view/"
.find:
    lea rax, [r12 + v_view_path_len]
    cmp rax, r13
    ja .missing
    mov rdi, r12
    mov esi, v_view_path_len
    lea rdx, [v_view_path]
    mov ecx, v_view_path_len
    call mem_eq
    test eax, eax
    jnz .named
    inc r12
    jmp .find
.named:
    add r12, v_view_path_len
    mov r14, r12
.name_end:
    cmp r14, r13
    jae .decode
    cmp byte [r14], '?'
    je .decode
    cmp byte [r14], '#'
    je .decode
    inc r14
    jmp .name_end
.decode:
    mov r13, r14
    sub r13, r12
    jz .missing
    lea rdi, [r13 + 8]
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    xor ecx, ecx
    call pct_decode
    test rax, rax
    jle .missing
    mov r13, rax
    mov rdi, rbx
    mov rsi, r13
    call sanitize_filename
    test eax, eax
    jz .missing
    mov rdi, rbx
    mov rsi, r13
    call find_file
    test rax, rax
    js .broken
    jz .missing
    mov rbx, rax
    ; a protected file says nothing
    cmp qword [rbx + ROW_CELLS + ROW_PASSWORD * CELL_SIZE], 0
    je .open
    cmp qword [rbx + ROW_CELLS + ROW_PASSWORD * CELL_SIZE + 8], 0
    jne .missing
.open:
    mov rdi, rbx
    call lookup_page
    test eax, eax
    jnz .missing
    call read_facts
    test eax, eax
    jz .missing
    cmp qword [w_rich], 0
    je .missing
    mov qword [p_token + 8], 0
    call make_addresses
    mov rdi, [ctx]
    call tmpl_begin

    mov edi, 4 * OUT_TOP
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL '{"version":"1.0","type":"link","title":"'
    lea rdi, [k_title]
    mov esi, k_title_len
    call .expanded
    test rdx, rdx
    jnz .titled
    mov rax, [f_title]
    mov rdx, [f_title + 8]
.titled:
    call .escaped
    mov rdi, rbx
    SBL '"'
    lea rdi, [k_site]
    mov esi, k_site_len
    call .expanded
    test rdx, rdx
    jz .site_done
    mov r12, rax
    mov r13, rdx
    mov rdi, rbx
    SBL ',"provider_name":"'
    mov rax, r12
    mov rdx, r13
    call .escaped
    mov rdi, rbx
    SBL '"'
.site_done:
    mov rdi, rbx
    SBL ',"provider_url":"'
    mov rax, [host_url]
    mov rdx, [host_url + 8]
    call .escaped
    mov rdi, rbx
    SBL '"}'
    call private_headers
    mov edi, 200
    lea rsi, [t_json]
    mov edx, t_json_len
    mov rcx, [rbx + SB.ptr]
    mov r8, [rbx + SB.len]
    call reply
    jmp .out
.missing:
    call not_found
    jmp .out
.broken:
    call api_internal
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; .expanded(member, len) -> rax, rdx = the owner's template of that name
.expanded:
    sub rsp, 8
    mov rdx, rsi
    mov rsi, rdi
    mov rdi, [view]
    call json_get
    mov rdi, rax
    call text_of
    test rdx, rdx
    jz .expanded_none
    mov rdi, rax
    mov rsi, rdx
    call expand
.expanded_none:
    add rsp, 8
    ret
.escaped:
    mov rsi, rax
    mov rdi, rbx
    jmp json_escape
