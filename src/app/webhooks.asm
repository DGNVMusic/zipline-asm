; Outgoing webhooks (src/lib/webhooks/): the JSON one and the Discord one, for
; uploads and new short URLs. A request queues what is to be sent, built while
; the database is at hand; hook_flush then forks a process that sends it, so
; nobody waits for the other server.

%include "macros.inc"
%include "structs.inc"
%include "syscalls.inc"
%include "db.inc"
%include "app.inc"
%include "client.inc"

extern req_arena, ralloc, sb_new, sb_init, sb_put, sb_putc, sb_put_u64, json_escape
extern json_parse, json_get, json_write, mem_copy, mem_eq
extern db_exec, db_q, db_params
extern tmpl_begin, tmpl_render
extern http_fetch, net_error, net_error_len
extern log_begin, log_msg, log_kv, log_kv_u64, log_end
extern fr_on, fr_id
extern st_file_requests_route
extern st_http_webhook_on_upload, st_http_webhook_on_shorten, st_http_webhook_on_file_request
extern st_discord_webhook_url, st_discord_username, st_discord_avatar_url
extern st_discord_on_upload_webhook_url, st_discord_on_upload_username
extern st_discord_on_upload_avatar_url, st_discord_on_upload_content, st_discord_on_upload_embed
extern st_discord_on_shorten_webhook_url, st_discord_on_shorten_username
extern st_discord_on_shorten_avatar_url, st_discord_on_shorten_content, st_discord_on_shorten_embed
extern st_discord_on_file_request_webhook_url, st_discord_on_file_request_username
extern st_discord_on_file_request_avatar_url, st_discord_on_file_request_content
extern st_discord_on_file_request_embed

%define BODY_CAP    (256 << 10)
%define ROOM        (6 << 20)       ; arena a hook may need while it is built
%define REPLY_CAP   (1 << 20)       ; a longer answer to a webhook is an error
%define TIMEOUT     30              ; seconds, to connect and for each read
%define ALARM       600             ; the sending process gives up altogether

struc JOB
    .next resq 1
    .kind resq 1
    .url  resq 2
    .body resq 2
endstruc

%define K_UPLOAD    0
%define K_REQUEST   1
%define K_SHORTEN   2
%define K_DISCORD_UPLOAD  3
%define K_DISCORD_SHORTEN 4

struc TARGET                        ; the Discord settings that apply
    .hook     resq 2
    .username resq 2
    .avatar   resq 2
    .content  resq 2
    .embed    resq 2
endstruc

section .rodata
LSTR log_name, "webhooks"
LSTR msg_failed, "webhook failed"
LSTR msg_sending, "error while sending webhook"
LSTR msg_upload_failed, "upload webhook failed"
LSTR msg_shorten_failed, "shorten webhook failed"
LSTR msg_sent_upload, "http upload webhook sent successfully"
LSTR msg_sent_shorten, "http shorten webhook sent successfully"
LSTR msg_no_room, "too much to prepare, webhook not sent"
LSTR msg_database, "could not read what the webhook reports"
LSTR msg_template, "the template expands too far, or asks base64 of text it cannot encode"
LSTR msg_fork, "could not start the webhook sender"
LSTR k_status, "status"
LSTR k_response, "response"
LSTR k_error, "error"
LSTR v_post, "POST"
LSTR t_upload, "upload"
LSTR t_request, "fileRequest"
LSTR v_t, "t"
LSTR v_f, "f"
LSTR k_file, "file"
LSTR k_url, "url"
LSTR k_user, "user"
LSTR k_filerequest, "fileRequest"
LSTR k_link, "link"
LSTR k_raw, "raw"
LSTR k_name, "name"
LSTR k_type, "type"
LSTR k_uploader, "uploaderName"
LSTR k_note, "uploaderNote"
LSTR k_created, "createdAt"
LSTR k_title, "title"
LSTR k_description, "description"
LSTR k_footer, "footer"
LSTR k_color, "color"
LSTR k_thumbnail, "thumbnail"
LSTR k_media, "imageOrVideo"
LSTR k_timestamp, "timestamp"
LSTR p_image, "image/"
LSTR p_video, "video/"
LSTR v_no_raw, "{unknown_property}"
LSTR v_zipline, "Zipline"
LSTR v_avatar, "https://raw.githubusercontent.com/diced/zipline/9b60147e112ec5b70170500b85c75ea621f41d03/public/zipline.png"

%macro HEADERS 2
%1: db "Content-Type: application/json", 13, 10, "x-zipline-webhook: true", 13, 10
    db "x-zipline-webhook-type: ", %2, 13, 10
%1_len equ $ - %1
%endmacro
HEADERS h_upload, "upload"
HEADERS h_request, "fileRequest"
HEADERS h_shorten, "shorten"
LSTR h_discord, `Content-Type: application/json\r\n`

SQL sql_upload, `WITH f AS (SELECT * FROM "File" WHERE "id" = $1), `, \
    `u AS (SELECT u.* FROM "User" u JOIN f ON u."id" = f."userId"), `, \
    `r AS (SELECT "id", "name", "vanity" FROM "FileRequest" WHERE "id" = $4), `, \
    `j AS (SELECT `, \
    `(SELECT json_build_object('id', "id", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'deletesAt', `, TS_OPEN, `"deletesAt"`, TS_CLOSE, \
    `, 'name', "name", 'originalName', "originalName", 'size', "size", 'type', "type", 'views', "views", `, \
    `'maxViews', "maxViews", 'favorite', "favorite", 'anonymous', "anonymous", `, \
    `'uploaderName', "uploaderName", 'uploaderNote', "uploaderNote", `, \
    `'discordPreviewMode', "discordPreviewMode", 'discordComponentEmbed', "discordComponentEmbed", `, \
    `'folderId', "folderId", 'fileRequestId', "fileRequestId", 'thumbnail', NULL, 'tags', '[]'::json) FROM f) AS file, `, \
    `json_build_object('raw', $2::text, 'returned', $3::text) AS link, `, \
    `(SELECT json_build_object('id', "id", 'name', "name", 'route', $5::text, 'vanity', "vanity") FROM r) AS request) `, \
    `SELECT json_build_object('file', j.file, 'url', NULL, `, \
    `'user', (SELECT json_build_object('id', "id", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'username', "username", 'role', "role", `, \
    `'view', "view", 'quickLinks', "quickLinks", 'totpEnabled', "totpSecret" IS NOT NULL) FROM u), `, \
    `'fileRequest', j.request, 'link', j.link, `, \
    `'metricsUser', CASE WHEN $6::boolean THEN (SELECT json_build_object(`, \
    `'files', (SELECT count(*) FROM "File" WHERE "userId" = u."id"), `, \
    `'urls', (SELECT count(*) FROM "Url" WHERE "userId" = u."id"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url" WHERE "userId" = u."id")) FROM u) END, `, \
    `'metricsZipline', CASE WHEN $6::boolean THEN json_build_object(`, \
    `'files', (SELECT count(*) FROM "File"), 'urls', (SELECT count(*) FROM "Url"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url")) END)::text, `, \
    `json_build_object('type', $7::text, 'data', CASE WHEN j.request IS NULL THEN `, \
    `json_build_object('user', `, HOOK_USER, `, 'file', j.file, 'link', j.link) ELSE `, \
    `json_build_object('user', `, HOOK_USER, `, 'file', j.file, 'link', j.link, 'fileRequest', j.request) END)::text `, \
    `FROM j WHERE j.file IS NOT NULL`

SQL sql_shorten, `WITH x AS (SELECT * FROM "Url" WHERE "id" = $1), `, \
    `u AS (SELECT u.* FROM "User" u JOIN x ON u."id" = x."userId"), `, \
    `j AS (SELECT (SELECT json_build_object(`, URL_FIELDS, `) FROM x) AS url, `, \
    `json_build_object('returned', $2::text) AS link) `, \
    `SELECT json_build_object('file', NULL, 'url', j.url, `, \
    `'user', (SELECT json_build_object('id', "id", 'createdAt', `, TS_OPEN, `"createdAt"`, TS_CLOSE, \
    `, 'updatedAt', `, TS_OPEN, `"updatedAt"`, TS_CLOSE, `, 'username', "username", 'role', "role", `, \
    `'view', "view", 'quickLinks', "quickLinks", 'totpEnabled', "totpSecret" IS NOT NULL) FROM u), `, \
    `'fileRequest', NULL, 'link', j.link, `, \
    `'metricsUser', CASE WHEN $3::boolean THEN (SELECT json_build_object(`, \
    `'files', (SELECT count(*) FROM "File" WHERE "userId" = u."id"), `, \
    `'urls', (SELECT count(*) FROM "Url" WHERE "userId" = u."id"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File" WHERE "userId" = u."id"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url" WHERE "userId" = u."id")) FROM u) END, `, \
    `'metricsZipline', CASE WHEN $3::boolean THEN json_build_object(`, \
    `'files', (SELECT count(*) FROM "File"), 'urls', (SELECT count(*) FROM "Url"), `, \
    `'storage', (SELECT coalesce(sum("size"), 0) FROM "File"), `, \
    `'fileViews', (SELECT coalesce(sum("views"), 0) FROM "File"), `, \
    `'urlViews', (SELECT coalesce(sum("views"), 0) FROM "Url")) END)::text, `, \
    `json_build_object('type', 'shorten', 'data', json_build_object('user', `, HOOK_USER, \
    `, 'url', j.url, 'link', j.link))::text `, \
    `FROM j WHERE j.url IS NOT NULL`

section .bss align=8
head:        resq 1                 ; JOB
tail:        resq 1
target:      resb TARGET_size
root:        resq 1                 ; the context document
ctx:         resq 2                 ; its text
payload:     resq 2                 ; the JSON webhook's text
mark:        resq 1
http_url:    resq 2
http_sb:     resb SB_size
discord_sb:  resb SB_size
http_buf:    resb BODY_CAP
discord_buf: resb BODY_CAP

section .text

; say(level, msg, len)
say:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rsi
    mov r12, rdx
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    call log_end
    add rsp, 8
    pop r12
    pop rbx
    ret

%macro SAY 2
    mov edi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call say
%endmacro

; ---------------------------------------------------------------- settings ---

; TAKE member, setting
%macro TAKE 2
    mov rax, [%2]
    mov [target + TARGET.%1], rax
    mov rax, [%2 + 8]
    mov [target + TARGET.%1 + 8], rax
%endmacro

; TAKE member, setting, fallback: `??` with "" as unset
%macro TAKE 3
    lea rsi, [%2]
    cmp qword [rsi + 8], 0
    jne %%set
    lea rsi, [%3]
%%set:
    mov rax, [rsi]
    mov [target + TARGET.%1], rax
    mov rax, [rsi + 8]
    mov [target + TARGET.%1 + 8], rax
%endmacro

; upload_target() -> eax = 1 when a Discord webhook is to be run for an upload
upload_target:
    cmp qword [fr_on], 0
    je .upload
    mov rax, [st_discord_on_file_request_webhook_url + 8]
    or rax, [st_discord_on_file_request_username + 8]
    or rax, [st_discord_on_file_request_avatar_url + 8]
    or rax, [st_discord_on_file_request_content + 8]
    or rax, [st_discord_on_file_request_embed + 8]
    jz .upload
    TAKE hook, st_discord_on_file_request_webhook_url, st_discord_on_upload_webhook_url
    TAKE username, st_discord_on_file_request_username, st_discord_on_upload_username
    TAKE avatar, st_discord_on_file_request_avatar_url, st_discord_on_upload_avatar_url
    mov rax, [st_discord_on_file_request_content + 8]
    or rax, [st_discord_on_file_request_embed + 8]
    jz .borrowed
    TAKE content, st_discord_on_file_request_content
    TAKE embed, st_discord_on_file_request_embed
    jmp .chosen
.borrowed:
    TAKE content, st_discord_on_upload_content
    TAKE embed, st_discord_on_upload_embed
    jmp .chosen
.upload:
    TAKE hook, st_discord_on_upload_webhook_url
    TAKE username, st_discord_on_upload_username
    TAKE avatar, st_discord_on_upload_avatar_url
    TAKE content, st_discord_on_upload_content
    TAKE embed, st_discord_on_upload_embed
.chosen:
    mov rax, [target + TARGET.content + 8]
    or rax, [target + TARGET.embed + 8]
    jz .no
    jmp hooked
.no:
    xor eax, eax
    ret

; hooked() -> eax = 1 when the target, or Discord as a whole, has a URL
hooked:
    cmp qword [target + TARGET.hook + 8], 0
    jne .yes
    TAKE hook, st_discord_webhook_url
    xor eax, eax
    cmp qword [target + TARGET.hook + 8], 0
    setne al
    ret
.yes:
    mov eax, 1
    ret

; shorten_target() -> eax = 1 when a Discord webhook is to be run for a new URL
shorten_target:
    mov rax, [st_discord_on_shorten_webhook_url + 8]
    or rax, [st_discord_on_shorten_username + 8]
    or rax, [st_discord_on_shorten_avatar_url + 8]
    or rax, [st_discord_on_shorten_content + 8]
    or rax, [st_discord_on_shorten_embed + 8]
    jz .no
    TAKE hook, st_discord_on_shorten_webhook_url
    TAKE username, st_discord_on_shorten_username
    TAKE avatar, st_discord_on_shorten_avatar_url
    TAKE content, st_discord_on_shorten_content
    TAKE embed, st_discord_on_shorten_embed
    jmp hooked
.no:
    xor eax, eax
    ret

; ---------------------------------------------------------------- building ---

; room() -> eax = 1 when the request arena can take another hook
room:
    mov rax, [req_arena]
    mov rcx, [rax + ARENA.end]
    sub rcx, [rax + ARENA.cur]
    cmp rcx, ROOM
    jb .no
    mov rcx, [rax + ARENA.cur]
    mov [mark], rcx
    mov eax, 1
    ret
.no:
    sub rsp, 8
    SAY 1, msg_no_room
    add rsp, 8
    xor eax, eax
    ret

; keep_cell(index, dst): a result column into the arena
keep_cell:
    push rbx
    push r12
    push r13
    mov r13, rsi
    mov rax, rdi
    shl rax, 4                      ; CELL_SIZE
    add rax, [db_q + PGQ.first]
    mov rbx, [rax + ROW_CELLS]
    mov r12, [rax + ROW_CELLS + 8]
    lea rdi, [r12 + 1]
    call ralloc
    mov [r13], rax
    mov [r13 + 8], r12
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    pop r13
    pop r12
    pop rbx
    ret

; fetch_context(sql, sql_len, nparams) -> eax = 1 with ctx, payload and root
fetch_context:
    sub rsp, 8
    call db_exec
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.first], 0
    je .failed
    xor edi, edi
    lea rsi, [ctx]
    call keep_cell
    mov edi, 1
    lea rsi, [payload]
    call keep_cell
    mov rdi, [req_arena]
    mov rsi, [ctx]
    mov rdx, [ctx + 8]
    call json_parse
    test rax, rax
    js .failed
    mov [root], rax
    mov eax, 1
    jmp .out
.failed:
    SAY 2, msg_database
    xor eax, eax
.out:
    add rsp, 8
    ret

; compact_payload(): PostgreSQL's spacing removed, into http_sb
compact_payload:
    sub rsp, 8
    lea rdi, [http_sb]
    lea rsi, [http_buf]
    mov edx, BODY_CAP
    call sb_init
    mov rdi, [req_arena]
    mov rsi, [payload]
    mov rdx, [payload + 8]
    call json_parse
    test rax, rax
    js .bad
    lea rdi, [http_sb]
    mov rsi, rax
    call json_write
    jmp .out
.bad:
    mov qword [http_sb + SB.overflow], 1
.out:
    add rsp, 8
    ret

; add_job(kind, url_ptr, url_len, sb): copy the body and queue it
add_job:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    cmp qword [r15 + SB.overflow], 0
    jne .out
    cmp qword [r15 + SB.len], 0
    je .out
    mov edi, JOB_size
    call ralloc
    mov rbx, rax
    mov qword [rbx + JOB.next], 0
    mov [rbx + JOB.kind], r12
    mov [rbx + JOB.url], r13
    mov [rbx + JOB.url + 8], r14
    mov rdi, [r15 + SB.len]
    mov [rbx + JOB.body + 8], rdi
    call ralloc
    mov [rbx + JOB.body], rax
    mov rdi, rax
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    call mem_copy
    cmp qword [head], 0
    je .first
    mov rax, [tail]
    mov [rax + JOB.next], rbx
    jmp .linked
.first:
    mov [head], rbx
.linked:
    mov [tail], rbx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; member(node, name, len) -> rax = its text | 0, rdx = length: strings only
member:
    sub rsp, 8
    call json_get
    xor edx, edx
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
    jmp .out
.none:
    xor eax, eax
.out:
    add rsp, 8
    ret

%macro MEMBER 2
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call member
%endmacro

; flag(node, name, len) -> eax = 1 when the member is true
flag:
    sub rsp, 8
    call json_get
    test rax, rax
    jz .out
    xor ecx, ecx
    cmp qword [rax + JSON.type], J_TRUE
    sete cl
    mov eax, ecx
.out:
    add rsp, 8
    ret

; PUT "bytes": to the Discord body
%macro PUT 1+
    lea rdi, [discord_sb]
    SBL %1
%endmacro

; put_string(ptr, len): a quoted, escaped string
put_string:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [discord_sb]
    mov esi, '"'
    call sb_putc
    mov rsi, rbx
    mov rdx, r12
    call json_escape
    mov esi, '"'
    call sb_putc
    add rsp, 8
    pop r12
    pop rbx
    ret

; put_template(ptr, len) -> eax = 1: what it expands to as a string, or "null"
; for no template; 0: it cannot be expanded
put_template:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    test rbx, rbx
    jz .null
    test r12, r12
    jz .null
    mov edi, 65536 * 2
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call tmpl_render
    test rax, rax
    js .failed
    mov rdi, [r13 + SB.ptr]
    mov rsi, [r13 + SB.len]
    call put_string
    jmp .yes
.null:
    PUT "null"
.yes:
    mov eax, 1
    jmp .out
.failed:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; color(ptr, len): parseInt(without "#", 16) | null
color:
    test rsi, rsi
    jz .none
    cmp byte [rdi], '#'
    jne .start
    inc rdi
    dec rsi
.start:
    xor eax, eax
    xor ecx, ecx
.digit:
    cmp rcx, rsi
    jae .done
    movzx edx, byte [rdi + rcx]
    mov r8d, edx
    sub r8d, '0'
    cmp r8d, 9
    jbe .add
    or edx, 32
    lea r8d, [rdx - 'a' + 10]
    sub edx, 'a'
    cmp edx, 5
    ja .done
.add:
    cmp ecx, 12                     ; no colour has this many
    jae .done
    shl rax, 4
    add rax, r8
    inc rcx
    jmp .digit
.done:
    test rcx, rcx
    jz .none
    lea rdi, [discord_sb]
    mov rsi, rax
    jmp sb_put_u64
.none:
    PUT "null"
    ret

; note_length(ptr, len) -> rax = bytes of the first 1024 UTF-16 units
note_length:
    xor eax, eax
    xor ecx, ecx                    ; units
.next:
    cmp rax, rsi
    jae .out
    movzx edx, byte [rdi + rax]
    mov r8d, 1                      ; bytes
    mov r9d, 1                      ; units
    cmp edx, 0x80
    jb .take
    mov r8d, 2
    cmp edx, 0xe0
    jb .take
    mov r8d, 3
    cmp edx, 0xf0
    jb .take
    mov r8d, 4
    mov r9d, 2
.take:
    add ecx, r9d
    cmp ecx, 1024
    ja .out
    add rax, r8
    jmp .next
.out:
    ret

; FIELD name_literal, ptr, len, inline: one of the embed's fields
%macro FIELD 4
    PUT %1
    mov rdi, %2
    mov rsi, %3
    call put_string
    PUT %4
%endmacro

; build_discord(subject) -> eax = 1 with the message in discord_sb
; subject: the "file" or "url" member of the context.
; [rsp]: 0 file, 8 url node, 16 request node, 24 raw, 32 raw len, 40 embed,
; 48 image, 56 video
build_discord:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 112
    lea rdi, [discord_sb]
    lea rsi, [discord_buf]
    mov edx, BODY_CAP
    call sb_init
    mov rdi, [root]
    call tmpl_begin
    mov rdi, [root]
    lea rsi, [k_file]
    mov edx, k_file_len
    call json_get
    test rax, rax
    jz .no_file
    cmp qword [rax + JSON.type], J_OBJECT
    je .file
.no_file:
    xor eax, eax
.file:
    mov [rsp], rax
    mov rdi, [root]
    lea rsi, [k_url]
    mov edx, k_url_len
    call json_get
    mov [rsp + 8], rax
    mov rdi, [root]
    lea rsi, [k_filerequest]
    mov edx, k_filerequest_len
    call json_get
    test rax, rax
    jz .no_request
    cmp qword [rax + JSON.type], J_OBJECT
    je .request
.no_request:
    xor eax, eax
.request:
    mov [rsp + 16], rax
    mov rdi, [root]
    lea rsi, [k_link]
    mov edx, k_link_len
    call json_get
    MEMBER rax, k_raw
    test rdx, rdx
    jnz .raw
    lea rax, [v_no_raw]
    mov edx, v_no_raw_len
.raw:
    mov [rsp + 24], rax
    mov [rsp + 32], rdx

    ; the embed's settings
    mov qword [rsp + 40], 0
    cmp qword [target + TARGET.embed + 8], 0
    je .username
    mov rdi, [req_arena]
    mov rsi, [target + TARGET.embed]
    mov rdx, [target + TARGET.embed + 8]
    call json_parse
    test rax, rax
    js .username
    cmp qword [rax + JSON.type], J_OBJECT
    jne .username
    mov [rsp + 40], rax

.username:
    PUT `{"username":`
    mov rdi, [target + TARGET.username]
    mov rsi, [target + TARGET.username + 8]
    test rsi, rsi
    jnz .named
    mov rdi, [st_discord_username]
    mov rsi, [st_discord_username + 8]
    test rsi, rsi
    jnz .named
    lea rdi, [v_zipline]
    mov esi, v_zipline_len
.named:
    call put_string
    PUT `,"avatar_url":`
    mov rdi, [target + TARGET.avatar]
    mov rsi, [target + TARGET.avatar + 8]
    test rsi, rsi
    jnz .pictured
    mov rdi, [st_discord_avatar_url]
    mov rsi, [st_discord_avatar_url + 8]
    test rsi, rsi
    jnz .pictured
    lea rdi, [v_avatar]
    mov esi, v_avatar_len
.pictured:
    call put_string
    PUT `,"content":`
    mov rdi, [target + TARGET.content]
    mov rsi, [target + TARGET.content + 8]
    call put_template
    test eax, eax
    jz .failed
    cmp qword [rsp + 16], 0
    je .embeds
    PUT `,"allowed_mentions":{"parse":[]}`
.embeds:
    mov r15, [rsp + 40]             ; the embed
    test r15, r15
    jnz .embed
    PUT `,"embeds":null}`
    jmp .done
.embed:
    PUT `,"embeds":[{"title":`
    MEMBER r15, k_title
    mov rdi, rax
    mov rsi, rdx
    call put_template
    test eax, eax
    jz .failed
    PUT `,"description":`
    MEMBER r15, k_description
    mov rdi, rax
    mov rsi, rdx
    call put_template
    test eax, eax
    jz .failed
    PUT `,"color":`
    MEMBER r15, k_color
    mov rdi, rax
    mov rsi, rdx
    call color
    PUT `,"timestamp":`
    mov rdi, r15
    lea rsi, [k_timestamp]
    mov edx, k_timestamp_len
    call flag
    test eax, eax
    jz .no_time
    mov rax, [rsp]
    test rax, rax
    jnz .dated
    mov rax, [rsp + 8]
.dated:
    MEMBER rax, k_created
    mov rdi, rax
    mov rsi, rdx
    call put_string
    jmp .footer
.no_time:
    PUT "null"
.footer:
    PUT `,"footer":`
    MEMBER r15, k_footer
    test rdx, rdx
    jz .no_footer
    mov rbx, rax
    mov r12, rdx
    mov r14, [discord_sb + SB.len]
    PUT `{"text":`
    mov rdi, rbx
    mov rsi, r12
    call put_template
    test eax, eax
    jz .failed
    ; a footer that expands to nothing is no footer
    mov rax, [discord_sb + SB.len]
    sub rax, r14
    cmp rax, 10                     ; {"text":""
    ja .footed
    mov [discord_sb + SB.len], r14
    jmp .no_footer
.footed:
    PUT "}"
    jmp .media
.no_footer:
    PUT "null"

.media:
    ; what kind of file it is
    xor r12d, r12d                  ; image
    xor r13d, r13d                  ; video
    cmp qword [rsp], 0
    je .kinds_known
    MEMBER [rsp], k_type
    mov rbx, rax
    mov r14, rdx
    cmp r14, p_image_len
    jb .kinds_known
    mov rdi, rbx
    mov esi, p_image_len
    lea rdx, [p_image]
    mov ecx, p_image_len
    call mem_eq
    mov r12d, eax
    mov rdi, rbx
    mov esi, p_video_len
    lea rdx, [p_video]
    mov ecx, p_video_len
    call mem_eq
    mov r13d, eax
.kinds_known:
    mov [rsp + 48], r12
    mov [rsp + 56], r13

; RAW_WHEN member_literal, kind_slot, setting
%macro RAW_WHEN 3
    PUT %1
    cmp qword [rsp + %2], 0
    je %%null
    mov rdi, r15
    lea rsi, [%3]
    mov edx, %3_len
    call flag
    test eax, eax
    jz %%null
    PUT `{"url":`
    mov rdi, [rsp + 24]
    mov rsi, [rsp + 32]
    call put_string
    PUT "}"
    jmp %%next
%%null:
    PUT "null"
%%next:
%endmacro
    RAW_WHEN `,"thumbnail":`, 48, k_thumbnail
    RAW_WHEN `,"image":`, 48, k_media
    RAW_WHEN `,"video":`, 56, k_media

    ; --- fields
    xor r12d, r12d                  ; how many so far
%macro COMMA 0
    test r12d, r12d
    jnz %%more
    PUT `,"fields":[`
    jmp %%put
%%more:
    PUT ","
%%put:
    inc r12d
%endmacro
    cmp qword [rsp + 16], 0
    je .uploader
    COMMA
    MEMBER [rsp + 16], k_name
    mov rbx, rax
    mov r14, rdx
    FIELD `{"name":"File Request","value":`, rbx, r14, `,"inline":true}`
.uploader:
    cmp qword [rsp], 0
    je .fields_done
    MEMBER [rsp], k_uploader
    test rdx, rdx
    jz .note
    mov rbx, rax
    mov r14, rdx
    COMMA
    FIELD `{"name":"Uploaded By","value":`, rbx, r14, `,"inline":true}`
.note:
    MEMBER [rsp], k_note
    test rdx, rdx
    jz .fields_done
    mov rbx, rax
    mov rdi, rax
    mov rsi, rdx
    call note_length
    mov r14, rax
    COMMA
    FIELD `{"name":"Note","value":`, rbx, r14, `,"inline":false}`
.fields_done:
    test r12d, r12d
    jz .no_fields
    PUT "]"
.no_fields:
    PUT "}]}"
.done:
    mov eax, 1
    cmp qword [discord_sb + SB.overflow], 0
    je .out
.failed:
    mov edi, 2
    lea rsi, [msg_template]
    mov edx, msg_template_len
    call say
    xor eax, eax
.out:
    add rsp, 112
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- hooks ---

; hook_upload(id (24 characters), url, url_len, raw_url, raw_len)
; A stored file: queue its webhooks. The file request is the current one.
FUNC hook_upload
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8

    lea rax, [st_http_webhook_on_upload]
    cmp qword [fr_on], 0
    je .chosen
    cmp qword [st_http_webhook_on_file_request + 8], 0
    je .chosen
    lea rax, [st_http_webhook_on_file_request]
.chosen:
    mov rcx, [rax]
    mov rax, [rax + 8]
    mov [http_url], rcx
    mov [http_url + 8], rax
    test rax, rax
    jnz .wanted
    call upload_target
    test eax, eax
    jz .out
.wanted:
    call room
    test eax, eax
    jz .out

    DBP 0, rbx, 24
    DBP 1, r14, r15
    DBP 2, r12, r13
    mov qword [db_params + 3 * 16], 0
    cmp qword [fr_on], 0
    je .route
    DBP 3, [fr_id], [fr_id + 8]
.route:
    DBP 4, [st_file_requests_route], [st_file_requests_route + 8]
    call upload_target
    DBPS 5, "f"
    test eax, eax
    jz .type
    DBPS 5, "t"
.type:
    ; the webhook for file requests has its own type
    DBPS 6, "upload"
    cmp qword [fr_on], 0
    je .query
    cmp qword [st_http_webhook_on_file_request + 8], 0
    je .query
    DBPS 6, "fileRequest"
.query:
    mov r14d, -1                    ; the JSON webhook's kind, -1: none
    xor r15d, r15d                  ; 1: a Discord message is ready
    lea rdi, [sql_upload]
    mov esi, sql_upload_len
    mov edx, 7
    call fetch_context
    test eax, eax
    jz .release

    ; --- build both before the arena is given back
    cmp qword [http_url + 8], 0
    je .discord
    call compact_payload
    mov r14d, K_UPLOAD
    cmp qword [fr_on], 0
    je .discord
    cmp qword [st_http_webhook_on_file_request + 8], 0
    je .discord
    mov r14d, K_REQUEST
.discord:
    call upload_target
    test eax, eax
    jz .release
    call build_discord
    mov r15d, eax
.release:
    mov rax, [req_arena]
    mov rcx, [mark]
    mov [rax + ARENA.cur], rcx
    test r15d, r15d
    jz .http
    mov edi, K_DISCORD_UPLOAD
    mov rsi, [target + TARGET.hook]
    mov rdx, [target + TARGET.hook + 8]
    lea rcx, [discord_sb]
    call add_job
.http:
    cmp r14d, -1
    je .out
    mov edi, r14d
    mov rsi, [http_url]
    mov rdx, [http_url + 8]
    lea rcx, [http_sb]
    call add_job
.out:
    mov qword [root], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; hook_shorten(id (24 characters), url, url_len): a new short URL
FUNC hook_shorten
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    cmp qword [st_http_webhook_on_shorten + 8], 0
    jne .wanted
    call shorten_target
    test eax, eax
    jz .out
.wanted:
    call room
    test eax, eax
    jz .out
    DBP 0, rbx, 24
    DBP 1, r12, r13
    call shorten_target
    DBPS 2, "f"
    test eax, eax
    jz .query
    DBPS 2, "t"
.query:
    mov r14d, -1
    xor r15d, r15d
    lea rdi, [sql_shorten]
    mov esi, sql_shorten_len
    mov edx, 3
    call fetch_context
    test eax, eax
    jz .release
    cmp qword [st_http_webhook_on_shorten + 8], 0
    je .discord
    call compact_payload
    mov r14d, K_SHORTEN
.discord:
    call shorten_target
    test eax, eax
    jz .release
    call build_discord
    mov r15d, eax
.release:
    mov rax, [req_arena]
    mov rcx, [mark]
    mov [rax + ARENA.cur], rcx
    test r15d, r15d
    jz .http
    mov edi, K_DISCORD_SHORTEN
    mov rsi, [target + TARGET.hook]
    mov rdx, [target + TARGET.hook + 8]
    lea rcx, [discord_sb]
    call add_job
.http:
    cmp r14d, -1
    je .out
    mov edi, r14d
    mov rsi, [st_http_webhook_on_shorten]
    mov rdx, [st_http_webhook_on_shorten + 8]
    lea rcx, [http_sb]
    call add_job
.out:
    mov qword [root], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ----------------------------------------------------------------- sending ---

; report(level, message, len): starts a log line, to be ended by the caller
report:
    sub rsp, 8
    push rsi
    push rdx
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    pop rsi
    pop rdi
    call log_msg
    add rsp, 8
    ret

%macro REPORT 2
    mov edi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call report
%endmacro

; send_job(job, reply buffer)
send_job:
    push rbx
    push r12
    push r13
    sub rsp, FETCH_size + 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, rsp
    mov ecx, FETCH_size / 8
    xor eax, eax
    rep stosq
    lea rax, [v_post]
    mov [rsp + FETCH.method], rax
    mov qword [rsp + FETCH.method_len], v_post_len
    mov rax, [rbx + JOB.url]
    mov [rsp + FETCH.url], rax
    mov rax, [rbx + JOB.url + 8]
    mov [rsp + FETCH.url_len], rax
    mov rax, [rbx + JOB.body]
    mov [rsp + FETCH.body], rax
    mov rax, [rbx + JOB.body + 8]
    mov [rsp + FETCH.body_len], rax
    mov [rsp + FETCH.out], r12
    mov qword [rsp + FETCH.out_cap], REPLY_CAP
    mov qword [rsp + FETCH.timeout], TIMEOUT
    mov qword [rsp + FETCH.redirects], 20
    mov rax, [rbx + JOB.kind]
    shl rax, 4
    lea rcx, [header_sets]
    mov rdx, [rcx + rax]
    mov [rsp + FETCH.headers], rdx
    mov rdx, [rcx + rax + 8]
    mov [rsp + FETCH.headers_len], rdx
    mov rdi, rsp
    call http_fetch
    mov r13, rax
    test rax, rax
    js .error
    cmp rax, 200
    jb .refused
    cmp rax, 299
    ja .refused
    cmp qword [rbx + JOB.kind], K_DISCORD_UPLOAD
    jae .out                        ; Discord's success is not logged
    cmp qword [rbx + JOB.kind], K_SHORTEN
    je .sent_shorten
    REPORT 0, msg_sent_upload
    jmp .status
.sent_shorten:
    REPORT 0, msg_sent_shorten
.status:
    lea rdi, [k_status]
    mov esi, k_status_len
    mov rdx, r13
    call log_kv_u64
    call log_end
    jmp .out
.refused:
    REPORT 2, msg_failed
    lea rdi, [k_response]
    mov esi, k_response_len
    mov rdx, r12
    mov rcx, [rsp + FETCH.out_len]
    mov eax, 2048
    cmp rcx, rax
    cmova rcx, rax
    call log_kv
    jmp .status
.error:
    mov rax, [rbx + JOB.kind]
    cmp rax, K_DISCORD_UPLOAD
    je .discord_upload
    cmp rax, K_DISCORD_SHORTEN
    je .discord_shorten
    REPORT 2, msg_sending
    jmp .why
.discord_upload:
    REPORT 2, msg_upload_failed
    jmp .why
.discord_shorten:
    REPORT 2, msg_shorten_failed
.why:
    lea rdi, [k_error]
    mov esi, k_error_len
    mov rdx, [net_error]
    mov rcx, [net_error_len]
    call log_kv
    call log_end
.out:
    add rsp, FETCH_size + 8
    pop r13
    pop r12
    pop rbx
    ret

; hook_flush(): send what was queued, from a process of its own
FUNC hook_flush
    push rbx
    push r12
    sub rsp, 8
    cmp qword [head], 0
    je .out
    SYSCALL SYS_fork
    test rax, rax
    js .no_process
    jnz .forget

    ; --- the sender: it holds none of the server's sockets
    mov edi, 3
    mov esi, -1
    xor edx, edx
    SYSCALL SYS_close_range
    test rax, rax
    jz .closed
    mov ebx, 3
.close:
    mov edi, ebx
    SYSCALL SYS_close
    inc ebx
    cmp ebx, 1024
    jb .close
.closed:
    mov edi, ALARM
    SYSCALL SYS_alarm
    mov edi, REPLY_CAP
    call ralloc
    mov r12, rax
    mov rbx, [head]
.send:
    test rbx, rbx
    jz .sent
    mov rdi, rbx
    mov rsi, r12
    call send_job
    mov rbx, [rbx + JOB.next]
    jmp .send
.sent:
    xor edi, edi
    SYSCALL SYS_exit_group
.no_process:
    SAY 2, msg_fork
.forget:
    mov qword [head], 0
    mov qword [tail], 0
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

section .data
align 8
header_sets:
    dq h_upload, h_upload_len, h_request, h_request_len, h_shorten, h_shorten_len
    dq h_discord, h_discord_len, h_discord, h_discord_len
