; Short URLs (src/server/routes/urls.dy.ts and api/user/urls).

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"

extern auth_require, user
extern http_header, query_get, read_json, json_get, ralloc, sb_new
extern reply, reply_json, reply_json_db, reply_redirect
extern api_error, api_error_msg, api_internal, not_found, res_header
extern sb_put, sb_putc, sb_put_u64, json_escape
extern mem_eq, mem_eq_nocase, mem_copy, parse_u64, trim
extern random_chars, make_cuid, password_hash, password_verify
extern access_token, query_token_ok, reply_token, rate_global
extern put_domain, put_path, set_domain, pick_domain
extern db_exec, db_text, db_script, db_q, db_params
extern log_begin, log_msg, log_kv, log_end
extern st_urls_length, st_urls_route, st_files_route, st_extensionless
extern st_delete_max_views

%define MAX_INT32     0x7fffffff
%define VANITY_UNITS  100
%define URL_BYTES     4096
%define CODE_MAX      128
%define CODE_ATTEMPTS 100

; the columns of sql_find
%define U_ID       0
%define U_PASSWORD 1
%define U_ENABLED  2
%define U_MAXVIEWS 3
%define U_VIEWS    4
%define U_DEST     5
%define U_PREVIEW  6


section .rodata
LSTR log_name, "urls"
LSTR msg_shortened, "shortened a URL"
LSTR msg_bad_password, "invalid password for URL"
LSTR k_user, "user"
LSTR k_to, "to"
LSTR k_url, "url"
LSTR k_vanity, "vanity"
LSTR k_destination, "destination"
LSTR k_enabled, "enabled"
LSTR k_preview, "discordPreviewMode"
LSTR k_embed, "discordComponentEmbed"
LSTR k_password, "password"
LSTR k_maxviews, "maxViews"
LSTR k_code, "code"
LSTR q_field, "searchField"
LSTR q_query, "searchQuery"
LSTR h_maxviews, "x-zipline-max-views"
LSTR h_nojson, "x-zipline-no-json"
LSTR h_domain, "x-zipline-domain"
LSTR h_password, "x-zipline-password"
LSTR h_agent, "user-agent"
LSTR h_cache, "cache-control"
LSTR v_nostore, "no-store"
LSTR v_true, "true"
LSTR v_false, "false"
LSTR v_t, "t"
LSTR v_f, "f"
LSTR v_destination, "destination"
LSTR v_components, "components"
LSTR v_none, "none"
LSTR v_http, "http://"
LSTR v_https, "https://"
LSTR crawler_bot, "discordbot"
LSTR crawler_sdk, "discord-embedded-app-sdk"
LSTR type_url, "url"
LSTR type_plain, "text/plain"           ; as upstream, without a charset
LSTR type_page, "text/html"
LSTR p_view_url, "/view/url/"
LSTR m_layout, "A valid enabled Components V2 layout is required."
LSTR no_preview, '<!doctype html><html><head><meta charset="utf-8"><meta name="robots" content="noindex,nofollow,noarchive"></head><body></body></html>'
; src/lib/reservedRoutes.ts, without the leading slash
reserved: db 9, "dashboard", 4, "auth", 3, "api", 3, "raw", 1, "r", 6, "invite", 4, "view"
    db 10, "robots.txt", 13, "manifest.json", 11, "favicon.ico", 0

SQL sql_find, `SELECT "id", "password", "enabled"::text, "maxViews"::text, "views"::text, "destination", "discordPreviewMode" FROM "Url" WHERE "id" = $1 OR "code" = $1 OR "vanity" = $1 LIMIT 2`
SQL sql_count_view, `UPDATE "Url" SET "views" = "views" + 1, "updatedAt" = now() WHERE "id" = $1 AND (coalesce("maxViews", 0) = 0 OR "views" < "maxViews")`
SQL sql_delete_viewed, `DELETE FROM "Url" WHERE "id" = $1 AND "maxViews" > 0 AND "views" >= "maxViews"`

SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`
SQL sql_lock_files, `LOCK TABLE "File" IN SHARE ROW EXCLUSIVE MODE`
SQL sql_lock_urls, `LOCK TABLE "Url" IN SHARE ROW EXCLUSIVE MODE`
; $1 identifier, $2 id to leave out, $3 files share the root, $4 extensionless
SQL sql_taken, `SELECT 1 WHERE EXISTS (SELECT 1 FROM "Url" WHERE ("id" = $1 OR "code" = $1 OR "vanity" = $1) `, \
    `AND "id" IS DISTINCT FROM $2) OR ($3::boolean AND EXISTS (SELECT 1 FROM "File" WHERE "name" = $1 `, \
    `OR ($4::boolean AND position('.' in $1) = 0 AND split_part("name", '.', 1) = $1)))`
SQL sql_quota, `SELECT 1 FROM "UserQuota" q WHERE q."userId" = $1 AND q."maxUrls" > 0 AND (SELECT count(*) FROM "Url" WHERE "userId" = $1) + 1 > q."maxUrls"`
SQL sql_quota_limit, `SELECT "maxUrls"::text FROM "UserQuota" WHERE "userId" = $1`
SQL sql_insert, `INSERT INTO "Url" ("id", "updatedAt", "userId", "destination", "code", "vanity", "maxViews", "password", "enabled", "discordPreviewMode") `, \
    `VALUES ($1, now(), $2, $3, $4, $5, $6, $7, coalesce($8::boolean, true), coalesce($9, 'destination')) `, \
    `RETURNING json_build_object(`, URL_FIELDS, `)::text`

SQL sql_list, `SELECT coalesce(json_agg(json_build_object(`, URL_FIELDS, `, 'password', "password" IS NOT NULL)), '[]')::text `, \
    `FROM "Url" WHERE "userId" = $1 AND ($2::text IS NULL OR (CASE $3::text WHEN 'vanity' THEN "vanity" `, \
    `WHEN 'code' THEN "code" ELSE "destination" END) ILIKE $2)`
SQL sql_get, `SELECT json_build_object(`, URL_FIELDS, `)::text, "discordPreviewMode" FROM "Url" WHERE "id" = $1 AND "userId" = $2`
SQL sql_delete, `DELETE FROM "Url" WHERE "id" = $1 AND "userId" = $2 RETURNING json_build_object(`, URL_FIELDS, `)::text`
SQL sql_update, `UPDATE "Url" SET "updatedAt" = now(), `, \
    `"vanity" = CASE WHEN $3::boolean THEN $4 ELSE "vanity" END, `, \
    `"password" = CASE WHEN $5::boolean THEN $6 ELSE "password" END, `, \
    `"maxViews" = CASE WHEN $7::boolean THEN $8::int ELSE "maxViews" END, `, \
    `"destination" = coalesce($9, "destination"), "enabled" = coalesce($10::boolean, "enabled"), `, \
    `"discordPreviewMode" = coalesce($11, "discordPreviewMode"), `, \
    `"discordComponentEmbed" = CASE WHEN $12::boolean THEN NULL ELSE "discordComponentEmbed" END `, \
    `WHERE "id" = $1 AND "userId" = $2 RETURNING json_build_object(`, URL_FIELDS, `)::text`

; The fields of a create or update request. A *_set flag says the member was
; present; pointer 0 then means null.
struc IN
    .vanity_set   resq 1
    .vanity       resq 2
    .dest_set     resq 1
    .dest         resq 2
    .enabled      resq 2        ; "t" or "f"
    .preview      resq 2
    .embed_set    resq 1
    .password_set resq 1
    .password     resq 2
    .views_set    resq 1
    .views        resq 2        ; decimal text
endstruc

section .bss align=8
in:        resb IN_size
code:      resb CODE_MAX
new_id:    resb 24
pw_hash:   resb 128
pw_len:    resq 1

section .text

; CELL ptr_reg, len_reg, column   (from the row in rbx)
%macro CELL 3
    mov %1, [rbx + ROW_CELLS + (%3) * CELL_SIZE]
    mov %2, [rbx + ROW_CELLS + (%3) * CELL_SIZE + 8]
%endmacro

; CELL_IS column, literal -> ZF clear when equal
%macro CELL_IS 2
    CELL rdi, rsi, %1
    lea rdx, [%2]
    mov ecx, %2_len
    call mem_eq
    test eax, eax
%endmacro

; url_find(identifier, len) -> rax = the one URL it names | 0 | -errno
FUNC url_find
    sub rsp, 8
    DBP 0, rdi, rsi
    DBCALL db_exec, sql_find, 1
    add rsp, 8
    test rax, rax
    jnz .out
    cmp qword [db_q + PGQ.nrows], 1
    jne .out
    mov rax, [db_q + PGQ.first]
.out:
    ret

; --------------------------------------------------------------- redirect ----

; url_delete_used(row): a link at its view limit goes, if so configured
url_delete_used:
    cmp qword [st_delete_max_views], 0
    je .out
    push rbx
    mov rbx, rdi
    CELL rcx, r8, U_ID
    DBP 0, rcx, r8
    DBCALL db_exec, sql_delete_viewed, 1
    pop rbx
.out:
    ret

; url_gate(row) -> eax = 0 it may be followed | 1 disabled
;   | 2 at its view limit (and deleted, if so configured)
FUNC url_gate
    push rbx
    push r12
    push r13
    mov rbx, rdi
    CELL_IS U_ENABLED, v_true
    mov r12d, 1
    jz .out
    xor r12d, r12d
    CELL rdi, rsi, U_MAXVIEWS
    test rdi, rdi
    jz .out
    call parse_u64
    test rax, rax
    jle .out
    mov r13, rax
    CELL rdi, rsi, U_VIEWS
    call parse_u64
    cmp rax, r13
    jl .out
    mov rdi, rbx
    call url_delete_used
    mov r12d, 2
.out:
    mov eax, r12d
    pop r13
    pop r12
    pop rbx
    ret

; url_count(row) -> rax = 0 the view is counted | 1 it could not be
;   | 2 the limit is used up | -1 a database error
FUNC url_count
    push rbx
    push r12
    push r13
    mov rbx, rdi
    CELL rcx, r8, U_ID
    DBP 0, rcx, r8
    DBCALL db_exec, sql_count_view, 1
    test rax, rax
    jnz .failed
    xor r12d, r12d
    cmp qword [db_q + PGQ.affected], 1
    je .out
    mov r12d, 1
    CELL rdi, rsi, U_MAXVIEWS
    test rdi, rdi
    jz .out
    call parse_u64
    test rax, rax
    jle .out
    mov rdi, rbx
    call url_delete_used
    mov r12d, 2
.out:
    mov rax, r12
    jmp .done
.failed:
    mov rax, -1
.done:
    pop r13
    pop r12
    pop rbx
    ret

; location_safe(ptr, len) -> rax = the address with other bytes than visible
; ASCII percent-encoded, rdx = length
FUNC location_safe
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + rsi * 2 + 8]
    call ralloc
    xor ecx, ecx
    xor edx, edx
.next:
    cmp rcx, r12
    jae .done
    movzx esi, byte [rbx + rcx]
    inc rcx
    cmp esi, 0x20
    jbe .encode
    cmp esi, 0x7f
    jae .encode
    mov [rax + rdx], sil
    inc rdx
    jmp .next
.encode:
    mov byte [rax + rdx], '%'
    mov edi, esi
    shr edi, 4
    call .digit
    mov [rax + rdx + 1], dil
    mov edi, esi
    and edi, 15
    call .digit
    mov [rax + rdx + 2], dil
    add rdx, 3
    jmp .next
.digit:
    add edi, '0'
    cmp edi, '9'
    jbe .got
    add edi, 'A' - '0' - 10
.got:
    ret
.done:
    add rsp, 8
    pop r12
    pop rbx
    ret

; is_crawler() -> 1 when Discord's preview fetcher is asking
is_crawler:
    push rbx
    push r12
    push r13
    lea rdi, [h_agent]
    mov esi, h_agent_len
    call http_header
    xor r13d, r13d
    test rax, rax
    jz .out
    mov rbx, rax
    lea r12, [rax + rdx]
.at:
    mov rax, r12
    sub rax, rbx
    cmp rax, crawler_bot_len
    jb .out
    mov rdi, rbx
    mov esi, crawler_bot_len
    lea rdx, [crawler_bot]
    mov ecx, crawler_bot_len
    call mem_eq_nocase
    test eax, eax
    jnz .yes
    mov rax, r12
    sub rax, rbx
    cmp rax, crawler_sdk_len
    jb .next
    mov rdi, rbx
    mov esi, crawler_sdk_len
    lea rdx, [crawler_sdk]
    mov ecx, crawler_sdk_len
    call mem_eq_nocase
    test eax, eax
    jnz .yes
.next:
    inc rbx
    jmp .at
.yes:
    mov r13d, 1
.out:
    mov eax, r13d
    pop r13
    pop r12
    pop rbx
    ret

; urls_route(identifier, len): GET <urls route>/:id
FUNC urls_route
    push rbx
    push r12
    push r13
    call url_find
    test rax, rax
    js .internal
    jz .missing
    mov rbx, rax
    mov rdi, rax
    call url_gate
    cmp eax, 1
    jae .missing

.password:
    CELL rdi, rsi, U_PASSWORD
    test rdi, rdi
    jz .open
    test rsi, rsi
    jz .open
    CELL rdx, rcx, U_ID
    lea rdi, [type_url]
    mov esi, type_url_len
    call query_token_ok
    test eax, eax
    jnz .open
    CELL r12, r13, U_ID             ; ids are letters and digits
    lea rdi, [r13 + 32]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "/view/url/"
    SBM r12, r13
    mov edi, 302
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_redirect
    jmp .out

.open:
    CELL_IS U_PREVIEW, v_none
    jz .count
    call is_crawler
    test eax, eax
    jz .count
    lea rdi, [h_cache]
    mov esi, h_cache_len
    lea rdx, [v_nostore]
    mov ecx, v_nostore_len
    call res_header
    mov edi, 200
    lea rsi, [type_page]
    mov edx, type_page_len
    lea rcx, [no_preview]
    mov r8d, no_preview_len
    call reply
    jmp .out

.count:
    ; the row stays valid: it lives in the arena, not in the query
    mov rdi, rbx
    call url_count
    test rax, rax
    js .internal
    jz .redirect
    cmp eax, 2
    je .missing
    mov edi, 9002
    call api_error
    jmp .out
.redirect:
    CELL rdi, rsi, U_DEST
    call location_safe
    cmp rdx, RES_EXTRA_MAX - 256
    ja .internal
    mov edi, 302
    mov rsi, rax
    call reply_redirect
    jmp .out
.missing:
    call not_found
    jmp .out
.internal:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------- validation ----

; host_ok(ptr, len) -> 1 for a name like "example.com" (upstream's
; z.regexes.domain): labels of letters, digits and inner hyphens, the last one
; letters only. Non-ASCII stands for the letters of international names.
host_ok:
    xor eax, eax
    test rsi, rsi
    jz .out
    cmp rsi, 253
    ja .out
    xor ecx, ecx                    ; cursor
    xor r8d, r8d                    ; start of the label
    xor r9d, r9d                    ; dots
    xor r10d, r10d                  ; the label has a non-letter
.next:
    cmp rcx, rsi
    jae .end
    movzx edx, byte [rdi + rcx]
    cmp edx, '.'
    je .dot
    cmp edx, 0x80
    jae .step
    mov r11d, edx
    or r11d, 32
    sub r11d, 'a'
    cmp r11d, 25
    jbe .step
    mov r10d, 1
    lea r11d, [rdx - '0']
    cmp r11d, 9
    jbe .step
    cmp edx, '-'
    jne .out
    cmp rcx, r8
    je .out                         ; leading hyphen
.step:
    inc rcx
    jmp .next
.dot:
    mov r11, rcx
    sub r11, r8
    jz .out
    cmp r11, 63
    ja .out
    cmp byte [rdi + rcx - 1], '-'
    je .out
    inc r9d
    inc rcx
    mov r8, rcx
    xor r10d, r10d
    jmp .next
.end:
    test r9d, r9d
    jz .out
    test r10d, r10d
    jnz .out
    mov r11, rcx
    sub r11, r8
    cmp r11, 2
    jb .out
    cmp r11, 63
    ja .out
    mov eax, 1
.out:
    ret

; url_ok(ptr, len) -> 1 for an http or https URL with a domain name
url_ok:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    cmp rsi, URL_BYTES
    ja .no
    xor ecx, ecx
.clean:
    cmp rcx, r12
    jae .scheme
    movzx eax, byte [rbx + rcx]
    inc rcx
    cmp eax, 0x20                   ; a space is fine past the host (host_ok sees)
    jb .no
    cmp eax, 0x7f
    je .no
    jmp .clean
.scheme:
    mov r13d, v_http_len
    cmp r12, v_http_len
    jb .no
    mov rdi, rbx
    mov esi, v_http_len
    lea rdx, [v_http]
    mov ecx, v_http_len
    call mem_eq_nocase
    test eax, eax
    jnz .authority
    mov r13d, v_https_len
    cmp r12, v_https_len
    jb .no
    mov rdi, rbx
    mov esi, v_https_len
    lea rdx, [v_https]
    mov ecx, v_https_len
    call mem_eq_nocase
    test eax, eax
    jz .no
.authority:
    add rbx, r13
    sub r12, r13
    xor ecx, ecx                    ; end of the authority
    xor r8d, r8d                    ; start of the host (after '@')
.find:
    cmp rcx, r12
    jae .found
    movzx eax, byte [rbx + rcx]
    cmp al, '/'
    je .found
    cmp al, '?'
    je .found
    cmp al, '#'
    je .found
    cmp al, '\'
    je .found
    inc rcx
    cmp al, '@'
    jne .find
    mov r8, rcx
    jmp .find
.found:
    add rbx, r8
    sub rcx, r8
    ; a port: digits after the last ':'
    mov rax, rcx
.port:
    test rax, rax
    jz .host
    dec rax
    movzx edx, byte [rbx + rax]
    cmp edx, ':'
    je .has_port
    sub edx, '0'
    cmp edx, 9
    jbe .port
    jmp .host
.has_port:
    lea rdi, [rbx + rax + 1]
    mov rsi, rcx
    sub rsi, rax
    dec rsi
    mov rcx, rax
    test rsi, rsi
    jz .host
    push rcx
    call parse_u64
    pop rcx
    cmp rax, 65535
    ja .no
.host:
    mov rdi, rbx
    mov rsi, rcx
    call host_ok
    jmp .out
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; vanity_ok(ptr, len) -> 1: at most 100 characters, not "/...", not reserved
vanity_ok:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    xor ecx, ecx
    xor eax, eax                    ; UTF-16 units
.unit:
    cmp rcx, r12
    jae .counted
    movzx edx, byte [rbx + rcx]
    inc rcx
    mov esi, edx
    and esi, 0xc0
    cmp esi, 0x80
    je .unit
    inc eax
    cmp edx, 0xf0
    jb .unit
    inc eax
    jmp .unit
.counted:
    cmp eax, VANITY_UNITS
    ja .no
    cmp byte [rbx], '/'
    je .no
    lea r13, [reserved]
.route:
    movzx ecx, byte [r13]
    test ecx, ecx
    jz .yes
    cmp r12, rcx
    jb .next_route
    je .compare
    cmp byte [rbx + rcx], '/'
    jne .next_route
.compare:
    mov rdi, rbx
    mov rsi, rcx
    lea rdx, [r13 + 1]
    call mem_eq_nocase
    test eax, eax
    jnz .no
.next_route:
    movzx ecx, byte [r13]
    lea r13, [r13 + rcx + 1]
    jmp .route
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

; mode_ok(ptr, len) -> 1 for a Discord preview mode
mode_ok:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
%macro MODE 1
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz .out
%endmacro
    MODE v_destination
    MODE v_components
    MODE v_none
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; MEMBER name, label_if_absent: rax = the member of the object in rbx
%macro MEMBER 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
    test rax, rax
    jz %2
%endmacro

; parse_body(object, patching) -> 1 | 0 when it does not fit the schema
parse_body:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [in]
    mov ecx, IN_size / 8
    xor eax, eax
    rep stosq

    ; vanity: string or null; creating also limits it
    MEMBER k_vanity, .destination
    mov qword [in + IN.vanity_set], 1
    cmp qword [rax + JSON.type], J_NULL
    je .destination
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call trim
    test rdx, rdx
    jz .no
    mov [in + IN.vanity], rax
    mov [in + IN.vanity + 8], rdx
    test r12, r12
    jnz .destination
    mov rdi, rax
    mov rsi, rdx
    call vanity_ok
    test eax, eax
    jz .no

.destination:
    MEMBER k_destination, .destination_absent
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call trim
    mov [in + IN.dest], rax
    mov [in + IN.dest + 8], rdx
    mov qword [in + IN.dest_set], 1
    mov rdi, rax
    mov rsi, rdx
    call url_ok
    test eax, eax
    jz .no
    jmp .enabled
.destination_absent:
    test r12, r12
    jz .no                          ; required when creating

.enabled:
    MEMBER k_enabled, .preview
    lea rcx, [v_t]
    cmp qword [rax + JSON.type], J_TRUE
    je .flag
    lea rcx, [v_f]
    cmp qword [rax + JSON.type], J_FALSE
    jne .no
.flag:
    mov [in + IN.enabled], rcx
    mov qword [in + IN.enabled + 8], 1

.preview:
    MEMBER k_preview, .embed
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    mov [in + IN.preview], rdi
    mov [in + IN.preview + 8], rsi
    call mode_ok
    test eax, eax
    jz .no

.embed:                             ; layouts are not implemented: only null
    MEMBER k_embed, .password
    cmp qword [rax + JSON.type], J_NULL
    jne .no
    mov qword [in + IN.embed_set], 1

.password:
    test r12, r12
    jz .yes                         ; creating takes these from headers
    MEMBER k_password, .views
    mov qword [in + IN.password_set], 1
    cmp qword [rax + JSON.type], J_NULL
    je .views
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    cmp qword [rax + JSON.len], 0
    je .views
    mov rcx, [rax + JSON.ptr]
    mov [in + IN.password], rcx
    mov rcx, [rax + JSON.len]
    mov [in + IN.password + 8], rcx

.views:
    MEMBER k_maxviews, .yes
    mov qword [in + IN.views_set], 1
    cmp qword [rax + JSON.type], J_NULL
    je .yes
    cmp qword [rax + JSON.type], J_NUMBER
    jne .no
    mov r13, rax
    mov rdi, [r13 + JSON.ptr]
    mov rsi, [r13 + JSON.len]
    call parse_u64
    test rax, rax
    js .no
    cmp rax, MAX_INT32
    ja .no
    mov rax, [r13 + JSON.ptr]
    mov [in + IN.views], rax
    mov rax, [r13 + JSON.len]
    mov [in + IN.views + 8], rax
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

; ------------------------------------------------------------ transactions ---

; lock_tables() -> 0 | -errno: inside a transaction, so names stay free
lock_tables:
    sub rsp, 8
    cmp qword [st_files_route + 8], 1
    jne .urls
    cmp qword [st_urls_route + 8], 1
    jne .urls
    DBCALL db_script, sql_lock_files, 0
    test rax, rax
    jnz .out
.urls:
    DBCALL db_script, sql_lock_urls, 0
.out:
    add rsp, 8
    ret

; identifier_taken(name, len, except_id, except_len) -> 1 | 0 | -errno
identifier_taken:
    sub rsp, 8
    DBP 0, rdi, rsi
    DBP 1, rdx, rcx
    DBPS 2, "f"
    cmp qword [st_files_route + 8], 1
    jne .files
    cmp qword [st_urls_route + 8], 1
    jne .files
    DBPS 2, "t"
.files:
    DBPS 3, "f"
    cmp qword [st_extensionless], 0
    je .query
    DBPS 3, "t"
.query:
    DBCALL db_exec, sql_taken, 4
    add rsp, 8
    test rax, rax
    jnz .out
    xor eax, eax
    cmp qword [db_q + PGQ.nrows], 0
    setne al
.out:
    ret

; --------------------------------------------------------------------- API ----

; api_urls_create(): POST /api/user/urls
extern hook_shorten, hook_flush
FUNC api_urls_create
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 48                     ; [0] domain, [16] views text, [32] nojson
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    xor esi, esi
    call parse_body
    test eax, eax
    jz .schema
    mov edi, 12
    STRING rsi, edx, "/api/user/urls"
    call rate_global
    test eax, eax
    jz .out

    ; --- headers
    mov qword [rsp + 16], 0
    mov qword [rsp + 24], 0
    lea rdi, [h_maxviews]
    mov esi, h_maxviews_len
    call http_header
    test rax, rax
    jz .nojson
    mov [rsp + 16], rax
    mov [rsp + 24], rdx
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    jle .schema
    cmp rax, MAX_INT32
    ja .schema
.nojson:
    mov qword [rsp + 32], 0
    lea rdi, [h_nojson]
    mov esi, h_nojson_len
    call http_header
    test rax, rax
    jz .domain
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    mov [rsp + 32], rax
    test eax, eax
    jnz .domain
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [v_false]
    mov ecx, v_false_len
    call mem_eq
    test eax, eax
    jz .schema
.domain:
    mov qword [rsp], 0
    mov qword [rsp + 8], 0
    lea rdi, [h_domain]
    mov esi, h_domain_len
    call http_header
    test rax, rax
    jz .password
    test rdx, rdx
    jz .password
    mov rdi, rax
    mov rsi, rdx
    call pick_domain
    mov [rsp], rax
    mov [rsp + 8], rdx
.password:
    mov qword [pw_len], 0
    lea rdi, [h_password]
    mov esi, h_password_len
    call http_header
    test rax, rax
    jz .preview
    test rdx, rdx
    jz .preview
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [pw_hash]
    call password_hash
    test rax, rax
    js .internal
    mov [pw_len], rax
.preview:
    mov rdi, [in + IN.preview]
    mov rsi, [in + IN.preview + 8]
    lea rdx, [v_components]
    mov ecx, v_components_len
    call mem_eq
    test eax, eax
    jnz .layout

    ; --- choose identifiers and insert, under the lock
    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .internal
    call lock_tables
    test rax, rax
    jnz .abort_internal
    cmp qword [in + IN.vanity], 0
    je .code
    mov rdi, [in + IN.vanity]
    mov rsi, [in + IN.vanity + 8]
    xor edx, edx
    xor ecx, ecx
    call identifier_taken
    test rax, rax
    js .abort_internal
    jnz .taken

.code:
    mov r14, [st_urls_length]       ; length of the code
    mov eax, 1
    test r14, r14
    cmovz r14, rax
    mov eax, CODE_MAX
    cmp r14, rax
    cmova r14, rax
    mov r15d, CODE_ATTEMPTS
.pick_code:
    lea rdi, [code]
    mov rsi, r14
    call random_chars
    test rax, rax
    jnz .abort_internal
    lea rdi, [code]
    mov rsi, r14
    xor edx, edx
    xor ecx, ecx
    call identifier_taken
    test rax, rax
    js .abort_internal
    jz .quota
    dec r15d
    jnz .pick_code
    jmp .abort_internal

.quota:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_quota, 1
    test rax, rax
    jnz .abort_internal
    cmp qword [db_q + PGQ.nrows], 0
    jne .over_quota

    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBP 2, [in + IN.dest], [in + IN.dest + 8]
    lea rax, [code]
    DBP 3, rax, r14
    DBP 4, [in + IN.vanity], [in + IN.vanity + 8]
    DBP 5, [rsp + 16], [rsp + 24]
    xor eax, eax
    mov [db_params + 6 * 16], rax
    mov rax, [pw_len]
    test rax, rax
    jz .enabled
    lea rcx, [pw_hash]
    mov [db_params + 6 * 16], rcx
    mov [db_params + 6 * 16 + 8], rax
.enabled:
    DBP 7, [in + IN.enabled], [in + IN.enabled + 8]
    DBP 8, [in + IN.preview], [in + IN.preview + 8]
    DBCALL db_text, sql_insert, 9
    test rax, rax
    jle .abort_internal
    mov r12, rax                    ; the row as JSON
    mov r13, rdx
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .internal

    ; --- the public address
    mov rdi, [rsp]
    mov rsi, [rsp + 8]
    call set_domain
    mov edi, 8192
    call sb_new
    mov rbx, rax
    mov rdi, rax
    call put_domain
    mov rcx, [in + IN.vanity]
    mov r8, [in + IN.vanity + 8]
    test rcx, rcx
    jnz .path
    lea rcx, [code]
    mov r8, r14
.path:
    mov rsi, [st_urls_route]
    mov rdx, [st_urls_route + 8]
    call put_path
    cmp qword [rbx + SB.overflow], 0
    jne .internal

    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_shortened]
    mov esi, msg_shortened_len
    call log_msg
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
    lea rdi, [k_to]
    mov esi, k_to_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call log_kv
    call log_end

    lea rdi, [new_id]
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call hook_shorten

    cmp qword [rsp + 32], 0
    je .json
    mov edi, 200
    lea rsi, [type_plain]
    mov edx, type_plain_len
    mov rcx, [rbx + SB.ptr]
    mov r8, [rbx + SB.len]
    call reply
    jmp .out
.json:
    ; the row's object with "url" added
    mov rdi, [rbx + SB.len]
    imul rdi, rdi, 6
    add rdi, r13
    add rdi, 32
    call sb_new
    mov r15, rax
    mov rdi, rax
    lea rdx, [r13 - 1]              ; without the closing brace
    SBM r12, rdx
    SBL `,"url":"`
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call json_escape
    SBL `"}`
    mov edi, 200
    mov rsi, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    call reply_json_db
    jmp .out

.taken:
    mov edi, 1042
    jmp .abort_with
.over_quota:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_quota_limit, 1
    test rax, rax
    jle .abort_internal
    mov r12, rax
    mov r13, rdx
    lea rdi, [rdx + 80]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "Shortening this URL would exceed your quota of "
    SBM r12, r13
    SBL " URLs."
    DBCALL db_script, sql_rollback, 0
    mov edi, 3012
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call api_error_msg
    jmp .out
.abort_with:
    mov ebx, edi
    DBCALL db_script, sql_rollback, 0
    mov edi, ebx
    call api_error
    jmp .out
.abort_internal:
    DBCALL db_script, sql_rollback, 0
.internal:
    call api_internal
    jmp .out
.layout:
    mov edi, 1000
    lea rsi, [m_layout]
    mov edx, m_layout_len
    call api_error_msg
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    call hook_flush
    add rsp, 48
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; api_urls_list(): GET /api/user/urls?searchField=&searchQuery=
FUNC api_urls_list
    push rbx
    push r12
    push r13
    push r14
    push r15
    call auth_require
    test eax, eax
    jz .out

    lea rdi, [q_field]
    mov esi, q_field_len
    call query_get
    test rax, rax
    jnz .field
    lea rax, [v_destination]
    mov edx, v_destination_len
.field:
    mov r14, rax
    mov r15, rdx
%macro FIELD 1
    mov rdi, r14
    mov rsi, r15
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jnz .field_ok
%endmacro
    FIELD v_destination
    FIELD k_vanity
    FIELD k_code
    jmp .schema
.field_ok:
    xor r12d, r12d                  ; pattern
    xor r13d, r13d
    lea rdi, [q_query]
    mov esi, q_query_len
    call query_get
    test rax, rax
    jz .query
    test rdx, rdx
    jz .schema
    mov rbx, rax
    mov r13, rdx
    lea rdi, [rdx + rdx + 8]
    call ralloc
    mov r12, rax
    mov byte [rax], '%'
    mov edx, 1
    xor ecx, ecx
.escape:
    cmp rcx, r13
    jae .escaped
    mov sil, [rbx + rcx]
    inc rcx
    cmp sil, '\'
    je .slash
    cmp sil, '%'
    je .slash
    cmp sil, '_'
    jne .store
.slash:
    mov byte [r12 + rdx], '\'
    inc rdx
.store:
    mov [r12 + rdx], sil
    inc rdx
    jmp .escape
.escaped:
    mov byte [r12 + rdx], '%'
    lea r13, [rdx + 1]
.query:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBP 1, r12, r13
    DBP 2, r14, r15
    DBCALL db_text, sql_list, 3
    test rax, rax
    jle .internal
    mov edi, 200
    mov rsi, rax
    call reply_json_db
    jmp .out
.schema:
    mov edi, 1000
    call api_error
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

; one_url(sql, sql_len, id, id_len): run it for (id, user) and reply with the
; object, or 9002
one_url:
    sub rsp, 8
    DBP 0, rdx, rcx
    DBP 1, [user + USER.id], [user + USER.id_len]
    mov edx, 2
    call db_text
    add rsp, 8
    test rax, rax
    js api_internal
    jz .missing
    mov edi, 200
    mov rsi, rax
    jmp reply_json_db
.missing:
    mov edi, 9002
    jmp api_error

%macro ONE_URL 2
FUNC %1
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    lea rdi, [%2]
    mov esi, %2_len
    mov rdx, r12
    mov rcx, r13
    call one_url
.out:
    pop r13
    pop r12
    pop rbx
    ret
%endmacro

; api_url_get / api_url_delete(id, len): /api/user/urls/:id
ONE_URL api_url_get, sql_get
ONE_URL api_url_delete, sql_delete

; api_url_patch(id, len): PATCH /api/user/urls/:id
FUNC api_url_patch
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi                    ; id
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    mov esi, 1
    call parse_body
    test eax, eax
    jz .schema

    DBP 0, r12, r13
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_get, 2
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .missing
    ; the mode it would have afterwards
    mov rdi, [in + IN.preview]
    mov rsi, [in + IN.preview + 8]
    test rdi, rdi
    jnz .mode
    CELL rdi, rsi, 1
.mode:
    lea rdx, [v_components]
    mov ecx, v_components_len
    call mem_eq
    test eax, eax
    jnz .layout

    mov rax, [in + IN.vanity_set]
    or rax, [in + IN.dest_set]
    or rax, [in + IN.embed_set]
    or rax, [in + IN.password_set]
    or rax, [in + IN.views_set]
    or rax, [in + IN.enabled]
    or rax, [in + IN.preview]
    jnz .change
    CELL rsi, rdx, 0                ; nothing to change
    mov edi, 200
    call reply_json_db
    jmp .out

.change:
    mov qword [pw_len], 0
    cmp qword [in + IN.password], 0
    je .begin
    mov rdi, [in + IN.password]
    mov rsi, [in + IN.password + 8]
    lea rdx, [pw_hash]
    call password_hash
    test rax, rax
    js .internal
    mov [pw_len], rax
.begin:
    DBCALL db_script, sql_begin, 0
    test rax, rax
    jnz .internal
    call lock_tables
    test rax, rax
    jnz .abort_internal
    cmp qword [in + IN.vanity], 0
    je .update
    mov rdi, [in + IN.vanity]
    mov rsi, [in + IN.vanity + 8]
    mov rdx, r12
    mov rcx, r13
    call identifier_taken
    test rax, rax
    js .abort_internal
    jnz .taken
.update:
    DBP 0, r12, r13
    DBP 1, [user + USER.id], [user + USER.id_len]
%macro SWITCH 2                     ; parameter, flag
    DBPS %1, "f"
    cmp qword [%2], 0
    je %%off
    DBPS %1, "t"
%%off:
%endmacro
    SWITCH 2, in + IN.vanity_set
    DBP 3, [in + IN.vanity], [in + IN.vanity + 8]
    SWITCH 4, in + IN.password_set
    xor eax, eax
    mov [db_params + 5 * 16], rax
    mov rax, [pw_len]
    test rax, rax
    jz .views
    lea rcx, [pw_hash]
    mov [db_params + 5 * 16], rcx
    mov [db_params + 5 * 16 + 8], rax
.views:
    SWITCH 6, in + IN.views_set
    DBP 7, [in + IN.views], [in + IN.views + 8]
    DBP 8, [in + IN.dest], [in + IN.dest + 8]
    DBP 9, [in + IN.enabled], [in + IN.enabled + 8]
    DBP 10, [in + IN.preview], [in + IN.preview + 8]
    SWITCH 11, in + IN.embed_set
    DBCALL db_text, sql_update, 12
    test rax, rax
    js .abort_internal
    jz .abort_missing
    mov r14, rax
    mov r15, rdx
    DBCALL db_script, sql_commit, 0
    test rax, rax
    jnz .internal
    mov edi, 200
    mov rsi, r14
    mov rdx, r15
    call reply_json_db
    jmp .out
.taken:
    DBCALL db_script, sql_rollback, 0
    mov edi, 1041
    call api_error
    jmp .out
.abort_missing:
    DBCALL db_script, sql_rollback, 0
.missing:
    mov edi, 9002
    call api_error
    jmp .out
.abort_internal:
    DBCALL db_script, sql_rollback, 0
.internal:
    call api_internal
    jmp .out
.layout:
    mov edi, 1000
    lea rsi, [m_layout]
    mov edx, m_layout_len
    call api_error_msg
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; check_url_password(identifier, len, password, password_len)
;   -> rax = token, rdx = its length | rax = 0, rcx = 9002 or 9000
FUNC check_url_password
    push rbx
    push r12
    push r13
    mov r12, rdx
    mov r13, rcx
    call url_find
    test rax, rax
    js .internal
    jz .refused
    mov rbx, rax
    CELL rdx, rcx, U_PASSWORD
    test rdx, rdx
    jz .refused
    test rcx, rcx
    jz .refused
    mov rdi, r12
    mov rsi, r13
    call password_verify
    test rax, rax
    js .internal
    jz .wrong
    CELL rdx, rcx, U_ID
    lea rdi, [type_url]
    mov esi, type_url_len
    call access_token
    test rax, rax
    jnz .out
.internal:
    mov ecx, 9000
    jmp .failed
.wrong:
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_bad_password]
    mov esi, msg_bad_password_len
    call log_msg
    lea rdi, [k_url]
    mov esi, k_url_len
    CELL rdx, rcx, U_ID
    call log_kv
    call log_end
.refused:
    mov ecx, 9002
.failed:
    xor eax, eax
    xor edx, edx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; api_url_password(id, len): POST /api/user/urls/:id/password
FUNC api_url_password
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    MEMBER k_password, .schema
    cmp qword [rax + JSON.type], J_STRING
    jne .schema
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call trim
    test rdx, rdx
    jz .schema
    push rax
    push rdx
    mov edi, 4
    mov esi, 2
    mov edx, 1
    xor ecx, ecx
    call rate_check
    mov ecx, eax
    pop rdx
    pop rax
    test ecx, ecx
    jz .out
    mov rcx, rdx
    mov rdx, rax
    mov rdi, r12
    mov rsi, r13
    call check_url_password
    test rax, rax
    jz .error
    mov rdi, rax
    mov rsi, rdx
    call reply_token
    jmp .out
.error:
    cmp ecx, 9000
    je .internal
    mov edi, ecx
    call api_error
    jmp .out
.schema:
    mov edi, 1000
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret
