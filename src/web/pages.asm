; The dashboard: server-rendered pages. A form is turned into the JSON (or the
; headers) the matching API route takes and handed to that route's handler, so
; validation and behaviour exist once. A page's data is a JSON tree built from
; the handlers' own replies.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"

extern req_method_post
extern request, response, req_arena, req_query, req_query_len, body_override
extern auth_require, user, reply, reply_redirect, res_header, get_cookie
extern ralloc, sb_new, sb_put, sb_putc, sb_put_u64, json_escape, json_parse, json_get
extern read_body, content_type_is, form_get, query_get, http_header, http_override
extern mem_eq, mem_eq_nocase, mem_copy, find_byte, parse_u64, pct_encode, fmt_u64
extern db_exec, db_text, db_q, db_params, access_token
extern tpl_render, bytes_text, i18n_lang, i18n_match, i18n_get, i18n_table
extern theme_options, theme_find, chosen_theme, cookie_theme, cookie_theme_len
extern api_setup_get, api_setup_post, api_login, api_logout, api_token_get
extern api_token_patch, api_sessions_get, api_sessions_delete, api_user_patch
extern api_files_list, api_file_get, api_file_patch, api_file_delete
extern api_files_bulk_patch, api_files_bulk_delete, api_recent, api_stats
extern api_urls_list, api_urls_create, api_url_get, api_url_patch, api_url_delete
extern api_upload, upload_form, files_for_page, set_domain, put_domain
extern st_user_registration
extern st_mfa_totp_enabled, passkeys_on, totp_state, totp_qr, totp_enrolment
extern api_totp_post, api_totp_delete, api_passkeys_get, api_passkey_delete
extern st_website_title, st_files_route, st_urls_route, st_pwa_enabled
extern st_features_metrics_enabled, st_features_metrics_admin_only, st_invites_enabled
extern st_return_https, st_max_file_size, st_features_file_requests, st_file_requests_route
extern storable, unlock_request, request_cookie, api_request_public, access_ok, not_found
extern type_file_request, type_file_request_len, api_internal
extern api_oauth_unlink, oauth_login, oauth_panel, st_oauth_bypass_local_login

%define PAGE_MAX    (4 << 20)
%define FORM_MAX    (1 << 20)
%define PER_PAGE    24
%define IDS_MAX     1000
%define LANGS       13
%define LANG_ENTRY  (32 + 11 * 16)

section .rodata
LSTR k_lang_cookie, "zipline_lang"
LSTR h_accept_language, "accept-language"
LSTR h_fetch_site, "sec-fetch-site"
LSTR h_origin, "origin"
LSTR h_host, "host"
LSTR h_set_cookie, "set-cookie"
LSTR h_csp, "content-security-policy"
LSTR h_frame, "x-frame-options"
LSTR h_nosniff, "x-content-type-options"
LSTR h_referrer, "referrer-policy"
LSTR h_cache, "cache-control"
LSTR h_disposition, "content-disposition"
LSTR v_csp, "default-src 'self'; img-src 'self' data:; media-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
LSTR v_deny, "DENY"
LSTR v_nosniff, "nosniff"
LSTR v_same_origin_policy, "same-origin"
LSTR v_no_store, "no-store"
LSTR v_same_origin, "same-origin"
LSTR v_none, "none"
LSTR v_http, "http://"
LSTR v_https, "https://"
LSTR v_form_type, "application/x-www-form-urlencoded"
LSTR type_html, "text/html; charset=utf-8"
LSTR type_text, "text/plain; charset=utf-8"
LSTR type_json, "application/json; charset=utf-8"
LSTR m_cross_site, "Cross-site request refused"
LSTR m_render, "The page could not be built"
LSTR a_login, "/auth/login"
LSTR a_setup, "/auth/setup"
LSTR a_dashboard, "/dashboard"
LSTR a_files, "/dashboard/files"
LSTR a_files_slash, "/dashboard/files/"
LSTR a_urls, "/dashboard/urls"
LSTR a_urls_ok, "/dashboard/urls?ok=1"
LSTR a_settings_ok, "/dashboard/settings?ok=1"
LSTR a_mfa_ok, "/dashboard/settings/mfa?ok=1"
LSTR a_mfa, "/dashboard/settings/mfa"
LSTR f_secret, "secret"
LSTR v_enable, "enable"
LSTR v_disable, "disable"
LSTR v_remove, "remove"
LSTR a_upload_file, "/dashboard/upload/file"
LSTR a_upload_text, "/dashboard/upload/text"
LSTR q_ok, "ok=1"
LSTR k_error, "error"
LSTR k_totp, "totp"
LSTR k_token, "token"
LSTR k_total, "total"
LSTR k_pages, "pages"
LSTR k_type, "type"
LSTR k_name, "name"
LSTR k_id, "id"
LSTR k_password, "password"
LSTR k_protected, "protected"
LSTR k_destination, "destination"
LSTR k_vanity, "vanity"
LSTR k_code, "code"
LSTR k_web, "web"
LSTR k_path, "path"
LSTR k_image, "image"
LSTR k_video, "video"
LSTR k_audio, "audio"
LSTR p_image, "image/"
LSTR p_video, "video/"
LSTR p_audio, "audio/"
LSTR t_file, "file"
LSTR t_url, "url"
LSTR h_max_views, "x-zipline-max-views"
LSTR h_url_password, "x-zipline-password"

; form and query field names
LSTR f_provider, "provider"
LSTR q_local, "local"
LSTR q_logged_out, "logged_out"
LSTR k_redirect_url, "redirectUrl"
LSTR a_logged_out, "/auth/login?logged_out=true"
LSTR a_discord, "/api/auth/oauth/discord"
LSTR a_github, "/api/auth/oauth/github"
LSTR a_google, "/api/auth/oauth/google"
LSTR a_oidc, "/api/auth/oauth/oidc"
LSTR f_username, "username"
LSTR f_password, "password"
LSTR f_confirm, "confirm"
LSTR f_code, "code"
LSTR f_current, "currentPassword"
LSTR f_name, "name"
LSTR f_original, "originalName"
LSTR f_type, "type"
LSTR f_max_views, "maxViews"
LSTR f_remove, "removePassword"
LSTR f_favorite, "favorite"
LSTR f_action, "action"
LSTR f_id, "id"
LSTR f_destination, "destination"
LSTR f_vanity, "vanity"
LSTR f_enabled, "enabled"
LSTR f_session, "session"
LSTR f_all, "all"
LSTR f_theme, "theme"
LSTR f_language, "language"
LSTR f_q, "q"
LSTR f_sort, "sort"
LSTR f_order, "order"
LSTR f_page, "page"
LSTR v_true, "true"
LSTR v_delete, "delete"
LSTR v_favorite, "favorite"
LSTR v_unfavorite, "unfavorite"
LSTR v_system, "system"
LSTR v_asc, "asc"
LSTR v_desc, "desc"
LSTR v_url, "url"
LSTR k_mismatch, "auth:setup.passwordMismatch"

; templates
LSTR n_head, "head"
%macro TPL 1
LSTR n_%1, %str(%1)
%endmacro
TPL login
TPL setup
TPL leave
TPL home
TPL files
TPL file
TPL upload_file
TPL upload_text
TPL uploaded
TPL urls
TPL url
TPL settings
TPL mfa
TPL message
TPL request

%macro SORT 2
section .rodata
%%v: db %1
%%vl equ $ - %%v
%%f: db %2
%%fl equ $ - %%f
section .data
    dq %%v, %%vl, %%f, %%fl
%endmacro
section .data
align 8
sorts:
    SORT "createdAt", "by_date"
    SORT "name", "by_name"
    SORT "size", "by_size"
    SORT "views", "by_views"
sorts_end:

LSTR h_request, "x-zipline-file-request"
LSTR h_request_token, "x-zipline-file-request-token"
LSTR k_protected_request, "passwordProtected"
LSTR k_open, "open"
LSTR k_expires_at, "expiresAt"
LSTR k_files_pages, "filesPages"
LSTR q_page, "page"
LSTR q_sent, "sent"
LSTR k_password_required, "fileRequests:public.passwordRequired"
LSTR k_password_invalid, "fileRequests:public.passwordInvalid"
LSTR m_slow_down, "Too many attempts. Wait a moment and try again."
SQL sql_page_request, `SELECT "id" FROM "FileRequest" WHERE "id" = $1 OR "vanity" = $1 LIMIT 1`
SQL sql_home, `SELECT json_build_object('files', (SELECT count(*) FROM "File" WHERE "userId" = $1), `, \
    `'types', COALESCE((SELECT json_agg(json_build_object('type', "type", 'count', c) ORDER BY c DESC, "type") `, \
    `FROM (SELECT "type", count(*) AS c FROM "File" WHERE "userId" = $1 GROUP BY "type") t), '[]'::json), `, \
    `'activity', (SELECT json_agg(json_build_object('x', 20 * i, 'day', to_char(day, 'YYYY-MM-DD'), 'uploads', n, `, \
    `'h', round(n * 100.0 / GREATEST(max_n, 1)), 'y', 100 - round(n * 100.0 / GREATEST(max_n, 1))) ORDER BY i) `, \
    `FROM (SELECT i, day, n, max(n) OVER () AS max_n FROM (SELECT i, (now() AT TIME ZONE 'UTC')::date - (29 - i) AS day, `, \
    `(SELECT count(*) FROM "File" f WHERE f."userId" = $1 AND (f."createdAt" AT TIME ZONE 'UTC')::date = `, \
    `(now() AT TIME ZONE 'UTC')::date - (29 - i)) AS n FROM generate_series(0, 29) i) a) b), `, \
    `'quota', (SELECT json_build_object('maxBytes', q."maxBytes", 'maxFiles', q."maxFiles", 'maxUrls', q."maxUrls", `, \
    `'usedBytes', (SELECT COALESCE(sum("size"), 0) FROM "File" WHERE "userId" = $1), `, \
    `'usedFiles', (SELECT count(*) FROM "File" WHERE "userId" = $1), `, \
    `'usedUrls', (SELECT count(*) FROM "Url" WHERE "userId" = $1)) FROM "UserQuota" q WHERE q."userId" = $1))::text`
SQL sql_protected, `SELECT 1 FROM "File" WHERE ("id" = $1 OR "name" = $1) AND "password" IS NOT NULL`

section .bss align=8
global page, signed, form, message, api_body
page:        resq 1             ; SB*: the data of the page being built
signed:      resq 1             ; 1: show the navigation
form:        resq 2             ; the urlencoded body
message:     resq 2             ; an error to show
api_body:    resq 2             ; the last handler's reply
body:        resq 1             ; SB*: a request body being built, or 0
members:     resq 1
number:      resb 32
number2:     resb 32
list:        resq 8             ; files page: page, pages, total, from, to
panel:       resq 2             ; settings page: the linked providers, as JSON

section .text

; --------------------------------------------------------------- the request ---

FUNC page_start
    mov qword [signed], 0
    mov qword [form], 0
    mov qword [form + 8], 0
    mov qword [message], 0
    mov qword [message + 8], 0
    mov qword [body], 0
    mov qword [files_for_page], 0
    ret

reset_response:
    mov qword [response + RES.status], 200
    mov qword [response + RES.ctype_len], 0
    mov qword [response + RES.body_len], 0
    ret

; redirect(location, len): after a form, or to the sign-in page
FUNC redirect
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 303
    jmp reply_redirect

; signed_in() -> 1 with `user` filled | 0, having replied nothing
signed_in:
    sub rsp, 8
    call auth_require
    test eax, eax
    jnz .out
    call reset_response
    xor eax, eax
.out:
    add rsp, 8
    ret

; page_user() -> 1 | 0 with a redirect to the sign-in page
FUNC page_user
    sub rsp, 8
    call signed_in
    test eax, eax
    jz .no
    mov qword [signed], 1
    jmp .out
.no:
    lea rdi, [a_login]
    mov esi, a_login_len
    call redirect
    xor eax, eax
.out:
    add rsp, 8
    ret

; same_origin() -> 1 | 0 with a 403. A browser says where a form came from; a
; post from elsewhere is refused even though the cookie is SameSite=Lax.
same_origin:
    push rbx
    push r12
    push r13
    lea rdi, [h_fetch_site]
    mov esi, h_fetch_site_len
    call http_header
    test rax, rax
    jz .origin
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_same_origin]
    mov ecx, v_same_origin_len
    call mem_eq
    test eax, eax
    jnz .yes
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [v_none]
    mov ecx, v_none_len
    call mem_eq
    test eax, eax
    jnz .yes
    jmp .no
.origin:
    lea rdi, [h_origin]
    mov esi, h_origin_len
    call http_header
    test rax, rax
    jz .yes                         ; not a browser
    mov rbx, rax
    mov r12, rdx
%macro SCHEME 1
    cmp r12, %1_len
    jb %%no
    mov rdi, rbx
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq_nocase
    test eax, eax
    jz %%no
    add rbx, %1_len
    sub r12, %1_len
    jmp .host
%%no:
%endmacro
    SCHEME v_http
    SCHEME v_https
    jmp .no
.host:
    lea rdi, [h_host]
    mov esi, h_host_len
    call http_header
    test rax, rax
    jz .no
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rbx
    mov rcx, r12
    call mem_eq_nocase
    test eax, eax
    jnz .yes
.no:
    mov edi, 403
    lea rsi, [type_text]
    mov edx, type_text_len
    lea rcx, [m_cross_site]
    mov r8d, m_cross_site_len
    call reply
    xor eax, eax
    jmp .out
.yes:
    mov eax, 1
.out:
    pop r13
    pop r12
    pop rbx
    ret

; form_post() -> 1 with `form` holding the body | 0 with the error replied
FUNC form_post
    sub rsp, 8
    call same_origin
    test eax, eax
    jz .out
    lea rdi, [v_form_type]
    mov esi, v_form_type_len
    call content_type_is
    test eax, eax
    jz .empty                       ; a button on its own may send nothing
    mov edi, FORM_MAX
    call read_body
    test rax, rax
    jz .failed
    mov [form], rax
    mov [form + 8], rdx
.empty:
    mov eax, 1
    jmp .out
.failed:
    xor eax, eax
.out:
    add rsp, 8
    ret

; field(name, len) -> rax = the form's value | 0, rdx = length
FUNC field
    mov rdx, rdi
    mov rcx, rsi
    mov rdi, [form]
    mov rsi, [form + 8]
    test rdi, rdi
    jz .none
    jmp form_get
.none:
    xor eax, eax
    xor edx, edx
    ret

; FIELD name -> rax, rdx
%macro FIELD 1
    lea rdi, [%1]
    mov esi, %1_len
    call field
%endmacro

; is(ptr, len, literal, len) -> eax: null never matches
is:
    test rdi, rdi
    jz .no
    jmp mem_eq
.no:
    xor eax, eax
    ret

%macro IS 1
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [%1]
    mov ecx, %1_len
    call is
%endmacro

; ------------------------------------------------- calling an API handler ---

; body_begin(): start the JSON body of the next call
body_begin:
    push rbx
    mov rdi, [form + 8]
    imul rdi, rdi, 6
    add rdi, 1024
    call sb_new
    mov [body], rax
    mov qword [members], 0
    mov rdi, rax
    SBL "{"
    pop rbx
    ret

; body_member(name, len): `,"name":`
body_member:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov rdi, [body]
    cmp qword [members], 0
    je .first
    SBL ","
.first:
    inc qword [members]
    SBL `"`
    SBM rbx, r12
    SBL `":`
    add rsp, 8
    pop r12
    pop rbx
    ret

; body_string(name, len, value, len)
body_string:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    call body_member
    mov rdi, [body]
    SBL `"`
    mov rsi, rbx
    mov rdx, r12
    call json_escape
    SBL `"`
    add rsp, 8
    pop r12
    pop rbx
    ret

; body_raw(name, len, json, len)
body_raw:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    call body_member
    mov rdi, [body]
    SBM rbx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; SEND member, field: add the form's field when it is filled in
%macro SEND 1
    FIELD %1
    test rdx, rdx
    jz %%skip
    lea rdi, [%1]
    mov esi, %1_len
    mov rcx, rdx
    mov rdx, rax
    call body_string
%%skip:
%endmacro

; body_count(name, len, value, len): a number typed into the form; empty is
; null, anything that is not digits goes as a string and is refused there
body_count:
    test rcx, rcx
    jz .null
    xor eax, eax
.digit:
    cmp rax, rcx
    jae .number
    movzx r8d, byte [rdx + rax]
    inc rax
    sub r8d, '0'
    cmp r8d, 9
    jbe .digit
    jmp body_string
.number:
    jmp body_raw
.null:
    STRING rdx, ecx, "null"
    jmp body_raw

; call_api(handler, p1, p2) -> rax = its status. The reply is moved aside: its
; body to `api_body`, an error's text to `message`. Cookies it set stay.
FUNC call_api
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rax, [body]
    test rax, rax
    jz .call
    mov rdi, rax
    SBL "}"
    mov rcx, [rdi + SB.ptr]
    mov [body_override], rcx
    mov rcx, [rdi + SB.len]
    mov [body_override + 8], rcx
.call:
    mov rdi, r12
    mov rsi, r13
    call rbx
    mov qword [body_override], 0
    mov qword [body], 0
    mov rbx, [response + RES.status]
    mov rax, [response + RES.body_ptr]
    mov rdx, [response + RES.body_len]
    mov [api_body], rax
    mov [api_body + 8], rdx
    cmp rbx, 400
    jb .out
    lea rdi, [k_error]
    mov esi, k_error_len
    call reply_member
    mov [message], rax
    mov [message + 8], rdx
.out:
    call reset_response
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret

; reply_member(name, len) -> rax = that string (or number) of the last API
; reply | 0, rdx = length
reply_member:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    cmp qword [api_body + 8], 0
    je .none
    mov rdi, [req_arena]
    mov rsi, [api_body]
    mov rdx, [api_body + 8]
    call json_parse
    test rax, rax
    js .none
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call json_get
    test rax, rax
    jz .none
    cmp qword [rax + JSON.type], J_STRING
    je .value
    cmp qword [rax + JSON.type], J_NUMBER
    je .value
    cmp qword [rax + JSON.type], J_TRUE
    jne .none
.value:
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
    test rax, rax
    jnz .out
    mov eax, 1                      ; `true` has no text
    jmp .out
.none:
    xor eax, eax
    xor edx, edx
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; CALL handler [, p1, p2] -> rax = status
%macro CALL_API 1-3 0, 0
    lea rdi, [%1]
    mov rsi, %2
    mov rdx, %3
    call call_api
%endmacro

; --------------------------------------------------------------- the data ---

; page_lang() -> rax = the language index
global page_lang
page_lang:
    push rbx
    lea rdi, [k_lang_cookie]
    mov esi, k_lang_cookie_len
    call get_cookie
    test rax, rax
    jz .header
    mov rdi, rax
    mov rsi, rdx
    call i18n_lang
    test rax, rax
    jns .out
.header:
    lea rdi, [h_accept_language]
    mov esi, h_accept_language_len
    call http_header
    test rax, rax
    jz .english
    mov rdi, rax
    mov rsi, rdx
    call i18n_match
    jmp .out
.english:
    xor eax, eax
.out:
    pop rbx
    ret

; lang_entry(index) -> rax = its row in i18n_table
lang_entry:
    imul rax, rdi, LANG_ENTRY
    lea rcx, [i18n_table]
    add rax, rcx
    ret

; data_text(name, len, value, len): `,"name":"value"`
data_text:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rdi, [page]
    SBL `,"`
    SBM rbx, r12
    SBL `":"`
    mov rsi, r13
    mov rdx, r14
    call json_escape
    SBL `"`
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; data_json(name, len, json, len): `,"name":<json>`
data_json:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov rdi, [page]
    SBL `,"`
    SBM rbx, r12
    SBL `":`
    test r14, r14
    jz .null
    SBM r13, r14
    jmp .out
.null:
    SBL "null"
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; data_number(name, len, value)
data_number:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rdi, [page]
    SBL `,"`
    SBM rbx, r12
    SBL `":`
    mov rsi, r13
    call sb_put_u64
    pop r13
    pop r12
    pop rbx
    ret

%macro TEXT 3
    STRING rdi, esi, %1
    mov rdx, %2
    mov rcx, %3
    call data_text
%endmacro

%macro JSONV 3
    STRING rdi, esi, %1
    mov rdx, %2
    mov rcx, %3
    call data_json
%endmacro

%macro NUMBER 2
    STRING rdi, esi, %1
    mov rdx, %2
    call data_number
%endmacro

%macro TRUE 1
    mov rdi, [page]
    SBL `,"`, %1, `":true`
%endmacro

; members(json, len): the members of an object, spliced into the page
FUNC splice
    cmp rsi, 2
    jbe .out                        ; "{}"
    push rbx
    lea rbx, [rsi - 2]
    lea rdx, [rdi + 1]
    push rdx
    push rdx
    mov rdi, [page]
    SBL ","
    pop rsi
    pop rsi
    mov rdx, rbx
    call sb_put
    pop rbx
.out:
    ret

; data_begin(extra): the page's data, with room for `extra` bytes beyond the
; common part
FUNC data_begin
    push rbx
    push r12
    push r13
    lea rdi, [rdi + 65536]
    call sb_new
    mov [page], rax
    mov rdi, rax
    SBL `{"site":"`
    mov rsi, [st_website_title]
    mov rdx, [st_website_title + 8]
    call json_escape
    SBL `"`
    call page_lang
    mov rdi, rax
    call lang_entry
    mov rbx, rax
    TEXT "lang", [rbx], [rbx + 8]
    mov r12, [st_files_route]
    mov r13, [st_files_route + 8]
    cmp r13, 1                      ; "/" adds nothing to a path
    jne .route
    xor r13d, r13d
.route:
    TEXT "files_route", r12, r13
    cmp qword [st_pwa_enabled], 0
    je .user
    TRUE "pwa"
.user:
    cmp qword [signed], 0
    je .message
    TRUE "signed_in"
    TEXT "username", [user + USER.name], [user + USER.name_len]
    ; what the navigation offers
    cmp qword [st_features_file_requests], 0
    je .no_requests
    TRUE "f_requests"
.no_requests:
    cmp qword [st_features_metrics_enabled], 0
    je .no_metrics
    cmp qword [user + USER.role], ROLE_ADMIN
    jae .metrics
    cmp qword [st_features_metrics_admin_only], 0
    jne .no_metrics
.metrics:
    TRUE "f_metrics"
.no_metrics:
    cmp qword [user + USER.role], ROLE_ADMIN
    jb .message
    TRUE "is_admin"
    cmp qword [st_invites_enabled], 0
    je .message
    TRUE "f_invites"
.message:
    cmp qword [message], 0
    je .saved
    TEXT "error", [message], [message + 8]
.saved:
    STRING rdi, esi, "ok"
    call query_get
    test rax, rax
    jz .out
    cmp qword [message], 0
    jne .out
    TRUE "saved"
.out:
    pop r13
    pop r12
    pop rbx
    ret

; node_add(object, key, key_len, type, ptr, len): a member added to a tree
node_add:
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    mov r15, r8
    mov [rsp], r9
    mov edi, JSON_size
    call ralloc
    mov [rax + JSON.type], r14
    mov [rax + JSON.ptr], r15
    mov rcx, [rsp]
    mov [rax + JSON.len], rcx
    mov [rax + JSON.key], r12
    mov [rax + JSON.key_len], r13
    mov qword [rax + JSON.child], 0
    mov rcx, [rbx + JSON.child]
    mov [rax + JSON.next], rcx
    mov [rbx + JSON.child], rax
    inc qword [rbx + JSON.len]
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ADD key, type, ptr, len (object in rbx)
%macro ADD_FLAG 1
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    mov ecx, J_TRUE
    xor r8d, r8d
    xor r9d, r9d
    call node_add
%endmacro

; string_of(object, key, len) -> rax = the member's string | 0, rdx
string_of:
    sub rsp, 8
    call json_get
    add rsp, 8
    xor edx, edx
    test rax, rax
    jz .out
    cmp qword [rax + JSON.type], J_STRING
    jne .none
    mov rdx, [rax + JSON.len]
    mov rax, [rax + JSON.ptr]
    ret
.none:
    xor eax, eax
.out:
    ret

%macro STRING_OF 1
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call string_of
%endmacro

; decorate(node): what the templates cannot work out for themselves
; - a file: image/video/audio, and a token for previewing a locked one
; - a short URL: its path, and whether the destination may be a link
decorate:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    cmp qword [rbx + JSON.type], J_OBJECT
    jne .children
    STRING_OF k_type
    mov r12, rax
    mov r13, rdx
    test rax, rax
    jz .url
    STRING_OF k_name
    test rax, rax
    jz .url
%macro KIND 2
    cmp r13, %1_len
    jb %%no
    mov rdi, r12
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
    jz %%no
    ADD_FLAG %2
%%no:
%endmacro
    KIND p_image, k_image
    KIND p_video, k_video
    KIND p_audio, k_audio
    mov rdi, rbx
    lea rsi, [k_password]
    mov edx, k_password_len
    call json_get
    test rax, rax
    jz .children
    cmp qword [rax + JSON.type], J_TRUE
    jne .children
    ADD_FLAG k_protected
    STRING_OF k_id
    test rax, rax
    jz .children
    lea rdi, [t_file]
    mov esi, t_file_len
    mov rcx, rdx
    mov rdx, rax
    call access_token
    test rax, rax
    jz .children
    mov rdi, rbx
    lea rsi, [k_token]
    mov r8, rax
    mov r9, rdx
    mov edx, k_token_len
    mov ecx, J_STRING
    call node_add
    jmp .children

.url:
    STRING_OF k_destination
    test rax, rax
    jz .children
    mov r12, rax
    mov r13, rdx
%macro LINKABLE 1
    cmp r13, %1_len
    jb %%no
    mov rdi, r12
    mov esi, %1_len
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq_nocase
    test eax, eax
    jnz .linkable
%%no:
%endmacro
    LINKABLE v_http
    LINKABLE v_https
    jmp .short
.linkable:
    ADD_FLAG k_web
.short:
    STRING_OF k_vanity
    test rax, rax
    jz .code
    test rdx, rdx
    jnz .path
.code:
    STRING_OF k_code
    test rax, rax
    jz .children
.path:
    mov r12, rax
    mov r13, rdx
    mov rdi, [st_urls_route + 8]
    lea rdi, [rdi + r13 * 2 + 16]
    add rdi, r13
    call sb_new
    mov r14, rax
    mov rdi, rax
    cmp qword [st_urls_route + 8], 1
    je .slash
    SBM [st_urls_route], [st_urls_route + 8]
.slash:
    SBL "/"
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    mov rdi, rbx
    lea rsi, [k_path]
    mov edx, k_path_len
    mov ecx, J_STRING
    mov r8, [r14 + SB.ptr]
    mov r9, [r14 + SB.len]
    call node_add

.children:
    mov r15, [rbx + JSON.child]
.next:
    test r15, r15
    jz .out
    cmp qword [r15 + JSON.type], J_ARRAY
    je .deeper
    cmp qword [r15 + JSON.type], J_OBJECT
    jne .skip
.deeper:
    mov rdi, r15
    call decorate
.skip:
    mov r15, [r15 + JSON.next]
    jmp .next
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; page_headers(): what every page is sent with
page_headers:
%macro HEADER 2
    lea rdi, [%1]
    mov esi, %1_len
    lea rdx, [%2]
    mov ecx, %2_len
    call res_header
%endmacro
    sub rsp, 8
    HEADER h_csp, v_csp
    HEADER h_frame, v_deny
    HEADER h_nosniff, v_nosniff
    HEADER h_referrer, v_same_origin_policy
    HEADER h_cache, v_no_store
    add rsp, 8
    ret

; page_send(template, len, status): render the data built so far
FUNC page_send
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov rbx, [page]
    mov rdi, rbx
    SBL "}"
    cmp qword [rbx + SB.overflow], 0
    jne .failed
    mov rdi, [req_arena]
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call json_parse
    test rax, rax
    js .failed
    mov r15, rax
    mov rdi, rax
    call decorate
    mov edi, PAGE_MAX
    call sb_new
    mov rbx, rax
    call page_lang
    mov r8, rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, r13
    mov rcx, r15
    call tpl_render
    cmp qword [rbx + SB.overflow], 0
    jne .failed
    call page_headers
    mov rdi, r14
    lea rsi, [type_html]
    mov edx, type_html_len
    mov rcx, [rbx + SB.ptr]
    mov r8, [rbx + SB.len]
    call reply
    jmp .out
.failed:
    mov edi, 500
    lea rsi, [type_text]
    mov edx, type_text_len
    lea rcx, [m_render]
    mov r8d, m_render_len
    call reply
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

%macro SEND_PAGE 1-2 200
    lea rdi, [n_%1]
    mov esi, n_%1_len
    mov edx, %2
    call page_send
%endmacro

; error_page(status, back, back_len): just `message` and a way back
error_page:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    xor edi, edi
    call data_begin
    TEXT "back", r12, r13
    mov rdx, rbx
    lea rdi, [n_message]
    mov esi, n_message_len
    call page_send
    pop r13
    pop r12
    pop rbx
    ret

%macro ERROR_PAGE 2
    mov rdi, %1
    lea rsi, [%2]
    mov edx, %2_len
    call error_page
%endmacro

%macro REDIRECT 1
    lea rdi, [%1]
    mov esi, %1_len
    call redirect
%endmacro

; -------------------------------------------------------- sign in and setup ---

; setup_needed() -> 1 | 0
setup_needed:
    sub rsp, 8
    CALL_API api_setup_get
    mov qword [message], 0
    xor ecx, ecx
    cmp rax, 200
    sete cl
    mov eax, ecx
    add rsp, 8
    ret

; flag(name, len) -> 1 when the query says name=true
flag:
    sub rsp, 8
    call query_get
    IS v_true
    add rsp, 8
    ret

section .data
align 8
sign_in_paths:
    dq a_discord, a_discord_len, a_github, a_github_len
    dq a_google, a_google_len, a_oidc, a_oidc_len
section .text

; login_page(totp, status)
login_page:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r14, rsi
    FIELD f_username
    mov r12, rax
    mov r13, rdx
    xor edi, edi
    call data_begin
    TEXT "typed", r12, r13
    cmp qword [st_user_registration], 0
    je .totp
    TRUE "registration"
.totp:
    ; the providers, and the password form unless it is bypassed
    mov rdi, [page]
    call oauth_login
    cmp qword [st_oauth_bypass_local_login], 0
    je .local
    test rax, rax
    jz .local
    cmp qword [req_method_post], 0
    jne .local
    lea rdi, [q_local]
    mov esi, q_local_len
    call flag
    test eax, eax
    jz .remote
.local:
    TRUE "local"
.remote:
    call passkeys_on
    test eax, eax
    jz .factor
    TRUE "passkeys"
.factor:
    test rbx, rbx
    jz .send
    TRUE "totp"
.send:
    SEND_PAGE login, r14d
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; send_credentials(): username and password (and code) of the form
send_credentials:
    sub rsp, 8
    call body_begin
    FIELD f_username
    lea rdi, [f_username]
    mov esi, f_username_len
    mov rcx, rdx
    mov rdx, rax
    call body_string
    FIELD f_password
    lea rdi, [f_password]
    mov esi, f_password_len
    mov rcx, rdx
    mov rdx, rax
    call body_string
    SEND f_code
    add rsp, 8
    ret

; GET|POST /auth/login
FUNC page_login
    push rbx
    call page_start
    cmp qword [req_method_post], 0
    jne .post
    call signed_in
    test eax, eax
    jnz .dashboard
    call setup_needed
    test eax, eax
    jnz .setup
    ; with only one provider and the password form bypassed, go straight there
    cmp qword [st_oauth_bypass_local_login], 0
    je .show
    lea rdi, [q_local]
    mov esi, q_local_len
    call flag
    test eax, eax
    jnz .show
    lea rdi, [q_logged_out]
    mov esi, q_logged_out_len
    call flag
    test eax, eax
    jnz .show
    xor edi, edi
    call oauth_login
    cmp rax, 1
    jne .show
    shl rdx, 4
    lea rax, [sign_in_paths]
    mov rdi, [rax + rdx]
    mov rsi, [rax + rdx + 8]
    call redirect
    jmp .out
.show:
    xor edi, edi
    mov esi, 200
    call login_page
    jmp .out
.post:
    call form_post
    test eax, eax
    jz .out
    call send_credentials
    CALL_API api_login
    cmp rax, 400
    jae .refused
    lea rdi, [k_totp]
    mov esi, k_totp_len
    call reply_member
    test rax, rax
    jnz .ask
.dashboard:
    REDIRECT a_dashboard
    jmp .out
.ask:
    mov edi, 1
    mov esi, 200
    call login_page
    jmp .out
.refused:
    mov rbx, rax                    ; the API's status
    FIELD f_code                    ; keep asking for it after a wrong one
    xor edi, edi
    test rax, rax
    setnz dil
    mov rsi, rbx
    call login_page
    jmp .out
.setup:
    REDIRECT a_setup
.out:
    pop rbx
    ret

; setup_page(status)
setup_page:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    FIELD f_username
    mov r12, rax
    mov r13, rdx
    xor edi, edi
    call data_begin
    TEXT "typed", r12, r13
    SEND_PAGE setup, ebx
    pop r13
    pop r12
    pop rbx
    ret

; GET|POST /auth/setup
FUNC page_setup
    push rbx
    push r12
    push r13
    call page_start
    call setup_needed
    test eax, eax
    jz .login
    cmp qword [req_method_post], 0
    je .get
    call form_post
    test eax, eax
    jz .out
    FIELD f_password
    mov rbx, rax
    mov r12, rdx
    FIELD f_confirm
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rbx
    mov rcx, r12
    test rdi, rdi
    jz .mismatch
    test rdx, rdx
    jz .mismatch
    call mem_eq
    test eax, eax
    jz .mismatch
    call send_credentials
    CALL_API api_setup_post
    mov rdi, rax
    cmp rax, 400
    jae .show
    call send_credentials           ; and sign in
    CALL_API api_login
    cmp rax, 400
    jae .login
    REDIRECT a_dashboard
    jmp .out
.mismatch:
    call page_lang
    mov rdi, rax
    lea rsi, [k_mismatch]
    mov edx, k_mismatch_len
    mov rcx, -1
    call i18n_get
    mov [message], rax
    mov [message + 8], rdx
    mov edi, 400
    jmp .show
.get:
    mov edi, 200
.show:
    call setup_page
    jmp .out
.login:
    REDIRECT a_login
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /auth/logout
FUNC page_logout
    push rbx
    push r12
    sub rsp, 8
    call page_start
    call same_origin
    test eax, eax
    jz .out
    CALL_API api_logout
    cmp rax, 400
    jae .login
    lea rdi, [k_redirect_url]
    mov esi, k_redirect_url_len
    call reply_member
    test rax, rax
    jnz .leave
    cmp qword [st_oauth_bypass_local_login], 0
    je .login
    REDIRECT a_logged_out
    jmp .out
.login:
    REDIRECT a_login
    jmp .out
.leave:
    ; the provider ends its session too. A form may only post to this server
    ; (the CSP), so a page does the leaving instead of a redirect.
    mov rbx, rax
    mov r12, rdx
    imul rdi, rdx, 6
    add rdi, 1024
    call data_begin
    TEXT "url", rbx, r12
    SEND_PAGE leave
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------- home ----

; GET /dashboard
FUNC page_home
    push rbx
    push r12
    push r13
    push r14
    push r15
    call page_start
    call page_user
    test eax, eax
    jz .out
    CALL_API api_stats
    cmp rax, 400
    jae .failed
    mov r12, [api_body]
    mov r13, [api_body + 8]
    CALL_API api_recent
    cmp rax, 400
    jae .failed
    mov r14, [api_body]
    mov r15, [api_body + 8]
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_home, 1
    test rax, rax
    js .failed
    jz .failed
    mov rbx, rax
    push rdx
    push rdx
    lea rdi, [r13 + r15 + 65536]
    add rdi, rdx
    call data_begin
    TRUE "nav_home"
    JSONV "stats", r12, r13
    JSONV "recent", r14, r15
    pop rsi
    pop rsi
    mov rdi, rbx
    call splice
    SEND_PAGE home
    jmp .out
.failed:
    ERROR_PAGE 500, a_dashboard
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------ files ----

%define LIST_PAGE  0
%define LIST_PAGES 8
%define LIST_TOTAL 16

; query(name, len) -> rax = the page's query value | "", rdx
query:
    sub rsp, 8
    call query_get
    add rsp, 8
    test rax, rax
    jnz .out
    lea rax, [v_system]
    xor edx, edx
.out:
    ret

; put_query(sb, key_literal...) helpers live inline below

struc FL
    .q      resq 2
    .sort   resq 1              ; an entry of `sorts`
    .asc    resq 1
    .fav    resq 1
    .page   resq 1
endstruc

; GET /dashboard/files
FUNC page_files
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, FL_size + 8
    call page_start
    call page_user
    test eax, eax
    jz .out

    lea rdi, [f_q]
    mov esi, f_q_len
    call query
    mov [rsp + FL.q], rax
    mov [rsp + FL.q + 8], rdx
    lea rax, [sorts]
    mov [rsp + FL.sort], rax
    lea rdi, [f_sort]
    mov esi, f_sort_len
    call query
    mov r12, rax
    mov r13, rdx
    lea rbx, [sorts]
.sort:
    lea rax, [sorts_end]
    cmp rbx, rax
    jae .sorted
    mov rdi, r12
    mov rsi, r13
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call mem_eq
    test eax, eax
    jz .next_sort
    mov [rsp + FL.sort], rbx
.next_sort:
    add rbx, 32
    jmp .sort
.sorted:
    lea rdi, [f_order]
    mov esi, f_order_len
    call query
    IS v_asc
    mov [rsp + FL.asc], rax
    lea rdi, [f_favorite]
    mov esi, f_favorite_len
    call query
    IS v_true
    mov [rsp + FL.fav], rax
    mov qword [rsp + FL.page], 1
    lea rdi, [f_page]
    mov esi, f_page_len
    call query
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    cmp rax, 1
    jl .paged
    cmp rax, 1000000
    jg .paged
    mov [rsp + FL.page], rax
.paged:

    ; "q=..&sort=..&order=..&favorite=true&", for the links to other pages
    mov rdi, [rsp + FL.q + 8]
    lea rdi, [rdi + rdi * 2 + 256]
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "q="
    mov rsi, [rsp + FL.q]
    mov rdx, [rsp + FL.q + 8]
    call pct_encode
    SBL "&sort="
    mov rbx, [rsp + FL.sort]
    SBM [rbx], [rbx + 8]
    SBL "&order="
    cmp qword [rsp + FL.asc], 0
    je .descending
    SBL "asc&"
    jmp .ordered
.descending:
    SBL "desc&"
.ordered:
    cmp qword [rsp + FL.fav], 0
    je .api
    SBL "favorite=true&"

.api:                               ; the same, as the API spells it
    mov rdi, [rsp + FL.q + 8]
    lea rdi, [rdi + rdi * 2 + 256]
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "perpage=24&page="
    mov rsi, [rsp + FL.page]
    call sb_put_u64
    SBL "&sortBy="
    mov rbx, [rsp + FL.sort]
    SBM [rbx], [rbx + 8]
    SBL "&order="
    cmp qword [rsp + FL.asc], 0
    je .api_desc
    SBL "asc"
    jmp .api_ordered
.api_desc:
    SBL "desc"
.api_ordered:
    cmp qword [rsp + FL.fav], 0
    je .api_search
    SBL "&favorite=true"
.api_search:
    cmp qword [rsp + FL.q + 8], 0
    je .api_done
    SBL "&searchQuery="
    mov rsi, [rsp + FL.q]
    mov rdx, [rsp + FL.q + 8]
    call pct_encode
.api_done:
    mov rbp, [req_query]
    mov rbx, [req_query_len]
    mov rax, [r15 + SB.ptr]
    mov [req_query], rax
    mov rax, [r15 + SB.len]
    mov [req_query_len], rax
    mov qword [files_for_page], 1
    CALL_API api_files_list
    mov [req_query], rbp
    mov [req_query_len], rbx
    cmp rax, 400
    jae .failed
    mov r12, [api_body]
    mov r13, [api_body + 8]
%macro COUNT 2
    lea rdi, [%1]
    mov esi, %1_len
    call reply_member
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .failed
    mov [list + %2], rax
%endmacro
    COUNT k_total, LIST_TOTAL
    COUNT k_pages, LIST_PAGES

    mov rdi, [r14 + SB.len]
    lea rdi, [r13 + rdi * 2 + 65536]
    add rdi, [rsp + FL.q + 8]
    add rdi, [rsp + FL.q + 8]
    call data_begin
    TRUE "nav_files"
    JSONV "list", r12, r13
    TEXT "q", [rsp + FL.q], [rsp + FL.q + 8]
    TEXT "base", [r14 + SB.ptr], [r14 + SB.len]
    cmp qword [rsp + FL.asc], 0
    je .sorts
    TRUE "ascending"
.sorts:
    cmp qword [rsp + FL.fav], 0
    je .options
    TRUE "favorite"
.options:
    mov rdi, [page]
    SBL `,"sorts":[`
    lea rbx, [sorts]
.option:
    lea rax, [sorts_end]
    cmp rbx, rax
    jae .options_done
    mov rdi, [page]
    lea rax, [sorts]
    cmp rbx, rax
    je .first_option
    SBL ","
.first_option:
    SBL `{"value":"`
    SBM [rbx], [rbx + 8]
    SBL `","`
    SBM [rbx + 16], [rbx + 24]
    SBL `":true`
    cmp rbx, [rsp + FL.sort]
    jne .closed
    SBL `,"selected":true`
.closed:
    SBL "}"
    add rbx, 32
    jmp .option
.options_done:
    SBL "]"
    cmp qword [list + LIST_TOTAL], 0
    jne .numbers
    TRUE "empty"
    jmp .send
.numbers:
    mov rax, [rsp + FL.page]
    dec rax
    imul rax, rax, PER_PAGE
    inc rax
    NUMBER "from", rax
    mov rax, [rsp + FL.page]
    imul rax, rax, PER_PAGE
    cmp rax, [list + LIST_TOTAL]
    jbe .to
    mov rax, [list + LIST_TOTAL]
.to:
    NUMBER "to", rax
    NUMBER "total", [list + LIST_TOTAL]
    cmp qword [rsp + FL.page], 1
    jbe .no_prev
    mov rax, [rsp + FL.page]
    dec rax
    NUMBER "prev", rax
.no_prev:
    mov rax, [rsp + FL.page]
    cmp rax, [list + LIST_PAGES]
    jae .send
    inc rax
    NUMBER "next", rax
.send:
    SEND_PAGE files
    jmp .out
.failed:
    ERROR_PAGE 400, a_files
.out:
    add rsp, FL_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; collect_ids() -> rax = the form's "id" values as a JSON array, rdx = length,
; rcx = how many
collect_ids:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rdi, [form + 8]
    imul rdi, rdi, 6
    add rdi, 64
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "["
    xor r14d, r14d
    mov rbx, [form]
    mov r12, rbx
    add r12, [form + 8]
.pair:
    cmp rbx, r12
    jae .done
    mov r13, rbx
.scan:
    cmp r13, r12
    jae .scanned
    cmp byte [r13], '&'
    je .scanned
    inc r13
    jmp .scan
.scanned:
    mov rdi, rbx
    mov rsi, r13
    sub rsi, rbx
    lea rdx, [f_id]
    mov ecx, f_id_len
    call form_get
    test rax, rax
    jz .next
    cmp r14, IDS_MAX
    jae .done
    mov rbp, rax
    mov rbx, rdx
    mov rdi, r15
    test r14, r14
    jz .first
    SBL ","
.first:
    SBL `"`
    mov rsi, rbp
    mov rdx, rbx
    call json_escape
    SBL `"`
    inc r14
.next:
    lea rbx, [r13 + 1]
    jmp .pair
.done:
    mov rdi, r15
    SBL "]"
    mov rax, [r15 + SB.ptr]
    mov rdx, [r15 + SB.len]
    mov rcx, r14
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; POST /dashboard/files/bulk
FUNC page_files_bulk
    push rbx
    push r12
    push r13
    push r14
    push r15
    call page_start
    call page_user
    test eax, eax
    jz .out
    call form_post
    test eax, eax
    jz .out
    call collect_ids
    test rcx, rcx
    jz .back
    mov r12, rax
    mov r13, rdx
    call body_begin
    STRING rdi, esi, "files"
    mov rdx, r12
    mov rcx, r13
    call body_raw
    FIELD f_action
    mov r14, rax
    mov r15, rdx
    IS v_delete
    test eax, eax
    jnz .delete
    mov rax, r14
    mov rdx, r15
    IS v_favorite
    mov ebx, eax
    mov rax, r14
    mov rdx, r15
    IS v_unfavorite
    or eax, ebx
    jz .back
    STRING rdi, esi, "favorite"
    STRING rdx, ecx, "false"
    test ebx, ebx
    jz .favorite
    STRING rdx, ecx, "true"
.favorite:
    call body_raw
    CALL_API api_files_bulk_patch
    jmp .answered
.delete:
    STRING rdi, esi, "delete_datasourceFiles"
    STRING rdx, ecx, "true"
    call body_raw
    CALL_API api_files_bulk_delete
.answered:
    cmp rax, 400
    jae .failed
.back:
    REDIRECT a_files
    jmp .out
.failed:
    ERROR_PAGE 400, a_files
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; file_url(id, len) -> rax = "/dashboard/files/<id>?ok=1", rdx
file_url:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    lea rdi, [rsi + rsi * 2 + 64]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL "/dashboard/files/"
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    SBL "?ok=1"
    mov rax, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    pop r13
    pop r12
    pop rbx
    ret

; file_page(id, len, status): the details and the edit form
file_page:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, [message]              ; the refused save's error survives
    mov rbx, [message + 8]
    CALL_API api_file_get, r12, r13
    cmp rax, 400
    jae .missing
    mov [message], r15
    mov [message + 8], rbx
    mov rbx, [api_body]
    mov r15, [api_body + 8]
    ; whether it has a password, which the API leaves out here
    DBP 0, r12, r13
    DBCALL db_exec, sql_protected, 1
    lea rdi, [r15 + 4096]
    call data_begin
    TRUE "nav_files"
    lea r12, [r15 - 1]              ; without the closing brace
    mov rdi, [page]
    SBL `,"file":`
    SBM rbx, r12
    cmp qword [db_q + PGQ.nrows], 0
    je .open
    SBL `,"password":true`
.open:
    SBL "}"
    mov rdx, r14
    lea rdi, [n_file]
    mov esi, n_file_len
    call page_send
    jmp .out
.missing:
    ERROR_PAGE 404, a_files
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET|POST /dashboard/files/:id
FUNC page_file
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call page_start
    call page_user
    test eax, eax
    jz .out
    cmp qword [req_method_post], 0
    jne .post
    mov rdi, r12
    mov rsi, r13
    mov edx, 200
    call file_page
    jmp .out
.post:
    call form_post
    test eax, eax
    jz .out
    call body_begin
    SEND f_name
    SEND f_original
    SEND f_type
    FIELD f_max_views
    lea rdi, [f_max_views]
    mov esi, f_max_views_len
    mov rcx, rdx
    mov rdx, rax
    call body_count
    FIELD f_remove
    IS v_true
    test eax, eax
    jz .password
    STRING rdi, esi, "password"
    STRING rdx, ecx, "null"
    call body_raw
    jmp .save
.password:
    SEND f_password
.save:
    CALL_API api_file_patch, r12, r13
    cmp rax, 400
    jae .refused
    lea rdi, [k_id]                 ; the id outlives a rename
    mov esi, k_id_len
    call reply_member
    mov rdi, rax
    mov rsi, rdx
    call file_url
    mov rdi, rax
    mov rsi, rdx
    call redirect
    jmp .out
.refused:
    mov rdi, r12
    mov rsi, r13
    mov edx, 400
    call file_page
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /dashboard/files/:id/delete
FUNC page_file_delete
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call page_start
    call page_user
    test eax, eax
    jz .out
    call same_origin
    test eax, eax
    jz .out
    CALL_API api_file_delete, r12, r13
    cmp rax, 400
    jae .failed
    REDIRECT a_files
    jmp .out
.failed:
    ERROR_PAGE 404, a_files
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /dashboard/files/:id/favorite
FUNC page_file_favorite
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call page_start
    call page_user
    test eax, eax
    jz .out
    call form_post
    test eax, eax
    jz .out
    call body_begin
    FIELD f_favorite
    IS v_true
    mov ebx, eax
    STRING rdi, esi, "favorite"
    STRING rdx, ecx, "false"
    test ebx, ebx
    jz .send
    STRING rdx, ecx, "true"
.send:
    call body_raw
    CALL_API api_file_patch, r12, r13
    cmp rax, 400
    jae .failed
    mov rdi, r12
    mov rsi, r13
    call file_url
    mov rdi, rax
    mov rsi, rdx
    call redirect
    jmp .out
.failed:
    ERROR_PAGE 404, a_files
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ----------------------------------------------------------------- upload ----

; upload_form_page(template, len, nav, nav_len, status)
upload_form_page:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    mov rbx, r8
    mov edi, 64
    call sb_new
    push rax
    push rax
    mov rdi, rax
    mov rsi, [st_max_file_size]
    call bytes_text
    xor edi, edi
    call data_begin
    mov rdi, [page]
    SBL `,"`
    SBM r14, r15
    SBL `":true`
    pop rax
    pop rax
    TEXT "size", [rax + SB.ptr], [rax + SB.len]
    mov rdi, r12
    mov rsi, r13
    mov rdx, rbx
    call page_send
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; upload_post(back, len): the form's files go through POST /api/upload
upload_post:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call same_origin
    test eax, eax
    jz .out
    mov qword [upload_form], 1
    CALL_API api_upload
    mov qword [upload_form], 0
    cmp rax, 400
    jae .failed
    mov rdi, [api_body + 8]
    call data_begin
    TRUE "nav_upload"
    mov rdi, [api_body]
    mov rsi, [api_body + 8]
    call splice
    ; how many, for the heading
    mov rdi, [req_arena]
    mov rsi, [api_body]
    mov rdx, [api_body + 8]
    call json_parse
    test rax, rax
    js .send
    mov rdi, rax
    STRING rsi, edx, "files"
    call json_get
    test rax, rax
    jz .send
    NUMBER "count", [rax + JSON.len]
.send:
    SEND_PAGE uploaded
    jmp .out
.failed:
    mov edi, 400
    mov rsi, r12
    mov rdx, r13
    call error_page
.out:
    pop r13
    pop r12
    pop rbx
    ret

%macro UPLOAD_PAGE 3
FUNC %1
    push rbx
    call page_start
    call page_user
    test eax, eax
    jz .out
    cmp qword [req_method_post], 0
    jne .post
    lea rdi, [n_%2]
    mov esi, n_%2_len
    STRING rdx, ecx, %3
    mov r8d, 200
    call upload_form_page
    jmp .out
.post:
    lea rdi, [a_%2]
    mov esi, a_%2_len
    call upload_post
.out:
    pop rbx
    ret
%endmacro
UPLOAD_PAGE page_upload_file, upload_file, "nav_upload"
UPLOAD_PAGE page_upload_text, upload_text, "nav_text"

; ------------------------------------------------------------------- urls ----

; urls_page(status): `message` and the typed destination survive the reload
urls_page:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r14, [message]
    mov r15, [message + 8]
    ; the list takes its own query; the page's "ok=1" is not one of its fields
    CALL_API api_urls_list
    cmp rax, 400
    jae .failed
    mov [message], r14
    mov [message + 8], r15
    mov r12, [api_body]
    mov r13, [api_body + 8]
    FIELD f_destination
    mov r14, rax
    mov r15, rdx
    lea rdi, [r13 + r15 + 4096]
    add rdi, r15
    call data_begin
    TRUE "nav_urls"
    JSONV "urls", r12, r13
    TEXT "typed", r14, r15
    mov rdx, rbx
    lea rdi, [n_urls]
    mov esi, n_urls_len
    call page_send
    jmp .out
.failed:
    ERROR_PAGE 500, a_dashboard
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET|POST /dashboard/urls
FUNC page_urls
    push rbx
    push r12
    push r13
    call page_start
    call page_user
    test eax, eax
    jz .out
    cmp qword [req_method_post], 0
    jne .post
    mov edi, 200
    call urls_page
    jmp .out
.post:
    call form_post
    test eax, eax
    jz .out
    call body_begin
    FIELD f_destination
    lea rdi, [f_destination]
    mov esi, f_destination_len
    mov rcx, rdx
    mov rdx, rax
    call body_string
    SEND f_vanity
    ; a new URL takes these two from headers
    FIELD f_max_views
    test rdx, rdx
    jz .password
    lea rdi, [h_max_views]
    mov esi, h_max_views_len
    mov rcx, rdx
    mov rdx, rax
    call http_override
.password:
    FIELD f_password
    test rdx, rdx
    jz .create
    lea rdi, [h_url_password]
    mov esi, h_url_password_len
    mov rcx, rdx
    mov rdx, rax
    call http_override
.create:
    CALL_API api_urls_create
    cmp rax, 400
    jae .refused
    REDIRECT a_urls_ok
    jmp .out
.refused:
    mov edi, 400
    call urls_page
.out:
    pop r13
    pop r12
    pop rbx
    ret

; url_page(id, len, status)
url_page:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, [message]
    mov rbx, [message + 8]
    CALL_API api_url_get, r12, r13
    cmp rax, 400
    jae .missing
    mov [message], r15
    mov [message + 8], rbx
    mov rbx, [api_body]
    mov r15, [api_body + 8]
    lea rdi, [r15 + 4096]
    call data_begin
    TRUE "nav_urls"
    JSONV "url", rbx, r15
    mov rdx, r14
    lea rdi, [n_url]
    mov esi, n_url_len
    call page_send
    jmp .out
.missing:
    ERROR_PAGE 404, a_urls
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET|POST /dashboard/urls/:id
FUNC page_url
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call page_start
    call page_user
    test eax, eax
    jz .out
    cmp qword [req_method_post], 0
    jne .post
    mov rdi, r12
    mov rsi, r13
    mov edx, 200
    call url_page
    jmp .out
.post:
    call form_post
    test eax, eax
    jz .out
    call body_begin
    SEND f_destination
    FIELD f_vanity
    test rdx, rdx
    jz .no_vanity
    lea rdi, [f_vanity]
    mov esi, f_vanity_len
    mov rcx, rdx
    mov rdx, rax
    call body_string
    jmp .views
.no_vanity:
    STRING rdi, esi, "vanity"
    STRING rdx, ecx, "null"
    call body_raw
.views:
    FIELD f_max_views
    lea rdi, [f_max_views]
    mov esi, f_max_views_len
    mov rcx, rdx
    mov rdx, rax
    call body_count
    FIELD f_enabled
    IS v_true
    mov ebx, eax
    STRING rdi, esi, "enabled"
    STRING rdx, ecx, "false"
    test ebx, ebx
    jz .enabled
    STRING rdx, ecx, "true"
.enabled:
    call body_raw
    FIELD f_remove
    IS v_true
    test eax, eax
    jz .password
    STRING rdi, esi, "password"
    STRING rdx, ecx, "null"
    call body_raw
    jmp .save
.password:
    SEND f_password
.save:
    CALL_API api_url_patch, r12, r13
    cmp rax, 400
    jae .refused
    REDIRECT a_urls_ok
    jmp .out
.refused:
    mov rdi, r12
    mov rsi, r13
    mov edx, 400
    call url_page
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /dashboard/urls/:id/delete
FUNC page_url_delete
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call page_start
    call page_user
    test eax, eax
    jz .out
    call same_origin
    test eax, eax
    jz .out
    CALL_API api_url_delete, r12, r13
    cmp rax, 400
    jae .failed
    REDIRECT a_urls
    jmp .out
.failed:
    ERROR_PAGE 404, a_urls
.out:
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------- settings ----

; settings_page(status): `message` survives the reload
settings_page:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbp, rdi
    mov r14, [message]
    mov r15, [message + 8]
    CALL_API api_token_get
    cmp rax, 400
    jae .failed
    lea rdi, [k_token]
    mov esi, k_token_len
    call reply_member
    mov r12, rax
    mov r13, rdx
    CALL_API api_sessions_get
    cmp rax, 400
    jae .failed
    mov [message], r14
    mov [message + 8], r15
    mov r14, [api_body]
    mov r15, [api_body + 8]
    mov rdi, [user + USER.id]
    mov rsi, [user + USER.id_len]
    call oauth_panel
    mov [panel], rax
    mov [panel + 8], rdx
    lea rdi, [r15 + r13 + 16384]
    add rdi, rdx
    call data_begin
    cmp qword [panel], 0
    je .no_oauth
    JSONV "oauth", [panel], [panel + 8]
.no_oauth:
    call passkeys_on
    or rax, [st_mfa_totp_enabled]
    jz .no_mfa
    TRUE "mfa"
.no_mfa:
    TRUE "nav_settings"
    TEXT "token", r12, r13
    JSONV "sessions", r14, r15
    call chosen_theme
    mov r12, rax
    mov r13, rdx
    mov rdi, [page]
    SBL `,"themes":`
    mov rsi, r12
    mov rdx, r13
    call theme_options
    SBL `,"languages":[`
    call page_lang
    mov r12, rax
    xor ebx, ebx
.language:
    cmp rbx, LANGS
    jae .languages
    mov rdi, rbx
    call lang_entry
    mov r13, rax
    mov rdi, [page]
    test rbx, rbx
    jz .first
    SBL ","
.first:
    SBL `{"code":"`
    SBM [r13], [r13 + 8]
    SBL `","name":"`
    SBM [r13 + 16], [r13 + 24]
    SBL `"`
    cmp rbx, r12
    jne .closed
    SBL `,"selected":true`
.closed:
    SBL "}"
    inc rbx
    jmp .language
.languages:
    mov rdi, [page]
    SBL "]"
    mov rdx, rbp
    lea rdi, [n_settings]
    mov esi, n_settings_len
    call page_send
    jmp .out
.failed:
    ERROR_PAGE 500, a_dashboard
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

%macro SETTINGS_START 0
    push rbx
    push r12
    push r13
    call page_start
    call page_user
    test eax, eax
    jz .out
%endmacro
%macro SETTINGS_END 0
.out:
    pop r13
    pop r12
    pop rbx
    ret
%endmacro

; GET /dashboard/settings
FUNC page_settings
    SETTINGS_START
    mov edi, 200
    call settings_page
    SETTINGS_END

; answer(status): back to the settings with a tick, or with the error
answered:
    sub rsp, 8
    cmp rdi, 400
    jae .refused
    REDIRECT a_settings_ok
    jmp .out
.refused:
    mov edi, 400
    call settings_page
.out:
    add rsp, 8
    ret

; POST /dashboard/settings/profile
FUNC page_settings_profile
    SETTINGS_START
    call form_post
    test eax, eax
    jz .out
    call body_begin
    FIELD f_username
    test rdx, rdx
    jz .password
    mov r12, rax                    ; the name it already has is no change
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call mem_eq
    test eax, eax
    jnz .password
    lea rdi, [f_username]
    mov esi, f_username_len
    mov rdx, r12
    mov rcx, r13
    call body_string
.password:
    SEND f_password
    SEND f_current
    CALL_API api_user_patch
    mov rdi, rax
    call answered
    SETTINGS_END

; POST /dashboard/settings/token
FUNC page_settings_token
    SETTINGS_START
    call same_origin
    test eax, eax
    jz .out
    CALL_API api_token_patch
    mov rdi, rax
    call answered
    SETTINGS_END

; POST /dashboard/settings/sessions
FUNC page_settings_sessions
    SETTINGS_START
    call form_post
    test eax, eax
    jz .out
    call body_begin
    FIELD f_all
    IS v_true
    test eax, eax
    jz .one
    STRING rdi, esi, "all"
    STRING rdx, ecx, "true"
    call body_raw
    jmp .send
.one:
    FIELD f_session
    STRING rdi, esi, "sessionId"
    mov rcx, rdx
    mov rdx, rax
    call body_string
.send:
    CALL_API api_sessions_delete
    mov rdi, rax
    call answered
    SETTINGS_END

; mfa_page(status): TOTP and passkeys. A secret the form just sent back is
; shown again, so a mistyped code does not mean scanning anew.
mfa_page:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 40                     ; a new secret
    mov rbp, rdi
    xor r14d, r14d                  ; the passkeys
    xor r15d, r15d
    call passkeys_on
    test eax, eax
    jz .data
    mov rbx, [message]
    mov r12, [message + 8]
    CALL_API api_passkeys_get
    cmp rax, 400
    jae .failed
    mov [message], rbx
    mov [message + 8], r12
    mov r14, [api_body]
    mov r15, [api_body + 8]
.data:
    lea rdi, [r15 + 8192]
    call data_begin
    TRUE "nav_settings"
    call passkeys_on
    test eax, eax
    jz .totp
    TRUE "passkeys"
    JSONV "keys", r14, r15
.totp:
    cmp qword [st_mfa_totp_enabled], 0
    je .send
    call totp_state
    cmp rax, -1
    je .failed
    test rax, rax
    jz .enrol
    TRUE "totp_on"
    jmp .send
.enrol:
    FIELD f_secret
    test rax, rax
    jz .fresh
    cmp rdx, 26
    jne .fresh
    xor ecx, ecx
.check:
    movzx r8d, byte [rax + rcx]
    lea r9d, [r8 - 'A']
    cmp r9d, 25
    jbe .fine
    sub r8d, '2'
    cmp r8d, 5
    ja .fresh
.fine:
    inc ecx
    cmp ecx, 26
    jb .check
    mov r12, rax
    mov rdi, rax
    call totp_qr
    jmp .shown
.fresh:
    mov r12, rsp
    mov rdi, rsp
    call totp_enrolment
.shown:
    test rax, rax
    jz .failed
    mov rbx, rax
    mov r13, rdx
    TRUE "totp_off"
    TEXT "secret", r12, 26
    TEXT "qr", rbx, r13
.send:
    mov rdx, rbp
    lea rdi, [n_mfa]
    mov esi, n_mfa_len
    call page_send
    jmp .out
.failed:
    ERROR_PAGE 500, a_dashboard
.out:
    add rsp, 40
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; GET|POST /dashboard/settings/mfa
FUNC page_settings_mfa
    SETTINGS_START
    cmp qword [req_method_post], 0
    jne .post
    mov edi, 200
    call mfa_page
    jmp .out
.post:
    call form_post
    test eax, eax
    jz .out
    call body_begin
    FIELD f_action
    mov r12, rax
    mov r13, rdx
    IS v_enable
    test eax, eax
    jnz .enable
    mov rax, r12
    mov rdx, r13
    IS v_disable
    test eax, eax
    jnz .disable
    SEND f_id
    CALL_API api_passkey_delete
    jmp .answer
.enable:
    SEND f_code
    SEND f_secret
    CALL_API api_totp_post
    jmp .answer
.disable:
    SEND f_code
    CALL_API api_totp_delete
.answer:
    cmp rax, 400
    jae .refused
    REDIRECT a_mfa_ok
    jmp .out
.refused:
    mov edi, 400
    call mfa_page
    SETTINGS_END

; POST /dashboard/settings/oauth: unlink a provider
FUNC page_settings_oauth
    SETTINGS_START
    call form_post
    test eax, eax
    jz .out
    call body_begin
    SEND f_provider
    CALL_API api_oauth_unlink
    mov rdi, rax
    call answered
    SETTINGS_END

; remember(cookie, len, value, len): a year, for this browser only
remember:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    mov r14, rdx
    mov r15, rcx
    lea rdi, [rsi + rcx + 128]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBM r12, r13
    SBL "="
    SBM r14, r15
    SBL "; Path=/; Max-Age=31536000; HttpOnly; SameSite=Lax"
    cmp qword [st_return_https], 0
    je .send
    SBL "; Secure"
.send:
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    mov rdx, [rbx + SB.ptr]
    mov rcx, [rbx + SB.len]
    call res_header
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; cookie_safe(ptr, len) -> 1 when the text can be a cookie's value
cookie_safe:
    xor eax, eax
    cmp rsi, 128
    ja .out
    xor ecx, ecx
.next:
    cmp rcx, rsi
    jae .yes
    movzx edx, byte [rdi + rcx]
    inc rcx
    cmp edx, 0x21
    jb .out
    cmp edx, 0x7e
    ja .out
    cmp edx, ';'
    je .out
    cmp edx, ','
    je .out
    cmp edx, '"'
    je .out
    cmp edx, '\'
    je .out
    jmp .next
.yes:
    mov eax, 1
.out:
    ret

; POST /dashboard/settings/appearance
FUNC page_settings_appearance
    SETTINGS_START
    call form_post
    test eax, eax
    jz .out
    FIELD f_theme
    test rdx, rdx
    jz .language
    mov r12, rax
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    call cookie_safe
    test eax, eax
    jz .language
    mov rax, r12
    mov rdx, r13
    IS v_system
    test eax, eax
    jnz .theme
    mov rdi, r12
    mov rsi, r13
    call theme_find
    test rax, rax
    jz .language
.theme:
    lea rdi, [cookie_theme]
    mov esi, cookie_theme_len
    mov rdx, r12
    mov rcx, r13
    call remember
.language:
    FIELD f_language
    test rdx, rdx
    jz .done
    mov r12, rax
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    call i18n_lang
    test rax, rax
    js .done
    lea rdi, [k_lang_cookie]
    mov esi, k_lang_cookie_len
    mov rdx, r12
    mov rcx, r13
    call remember
.done:
    REDIRECT a_settings_ok
    SETTINGS_END

; GET /dashboard/settings/uploader?type=file|url: a ShareX configuration
FUNC page_uploader
    SETTINGS_START
    xor ebx, ebx                    ; 1: the URL shortener
    lea rdi, [f_type]
    mov esi, f_type_len
    call query
    IS v_url
    mov ebx, eax
    CALL_API api_token_get
    cmp rax, 400
    jae .failed
    lea rdi, [k_token]
    mov esi, k_token_len
    call reply_member
    mov r12, rax
    mov r13, rdx

    mov edi, 4096
    call sb_new
    push rax
    push rax
    xor edi, edi
    xor esi, esi
    call set_domain
    mov rdi, [rsp]
    call put_domain                 ; scheme and host
    mov rdi, rax
    mov edi, 16384
    call sb_new
    mov rdi, rax
    push rax
    push rax
    SBL `{\n  "Version": "15.0.0",\n  "Name": "`
    mov rsi, [st_website_title]
    mov rdx, [st_website_title + 8]
    call json_escape
    test ebx, ebx
    jnz .shortener
    SBL ` - File",\n  "DestinationType": "ImageUploader, TextUploader, FileUploader",\n  "RequestMethod": "POST",\n  "RequestURL": "`
    jmp .address
.shortener:
    SBL ` - URL",\n  "DestinationType": "URLShortener",\n  "RequestMethod": "POST",\n  "RequestURL": "`
.address:
    mov rax, [rsp + 16]             ; the origin
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    call json_escape
    test ebx, ebx
    jnz .shorten_path
    SBL `/api/upload",\n  "Headers": { "authorization": "`
    jmp .token
.shorten_path:
    SBL `/api/user/urls",\n  "Headers": { "authorization": "`
.token:
    mov rsi, r12
    mov rdx, r13
    call json_escape
    test ebx, ebx
    jnz .shorten_tail
    SBL `" },\n  "Body": "MultipartFormData",\n  "FileFormName": "file",\n  "URL": "{json:files[0].url}"\n}\n`
    jmp .send
.shorten_tail:
    SBL `" },\n  "Body": "JSON",\n  "Data": "{\\"destination\\":\\"{input}\\"}",\n  "URL": "{json:url}"\n}\n`
.send:
    lea rdi, [h_disposition]
    mov esi, h_disposition_len
    test ebx, ebx
    jnz .name_url
    STRING rdx, ecx, `attachment; filename="zipline-file.sxcu"`
    jmp .named
.name_url:
    STRING rdx, ecx, `attachment; filename="zipline-url.sxcu"`
.named:
    call res_header
    call page_headers
    pop rax
    pop rax
    mov edi, 200
    lea rsi, [type_json]
    mov edx, type_json_len
    mov rcx, [rax + SB.ptr]
    mov r8, [rax + SB.len]
    call reply
    add rsp, 16
    jmp .out
.failed:
    ERROR_PAGE 500, a_dashboard
    SETTINGS_END

; ------------------------------------------------- the page of a file request ---

struc RQ
    .slug   resq 2
    .id     resq 2
    .token  resq 2              ; from the cookie, pointer 0: none
    .path   resq 2              ; "<route>/<slug>"
    .status resq 1
    .pad    resq 1
endstruc

; request_path(rq): fill .path
request_path:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov rax, [rbx + RQ.slug + 8]
    lea rax, [rax + rax * 2]
    mov rdi, [st_file_requests_route + 8]
    lea rdi, [rdi + rax + 16]
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBM [st_file_requests_route], [st_file_requests_route + 8]
    SBL "/"
    mov rsi, [rbx + RQ.slug]
    mov rdx, [rbx + RQ.slug + 8]
    call pct_encode
    mov rax, [r12 + SB.ptr]
    mov [rbx + RQ.path], rax
    mov rax, [r12 + SB.len]
    mov [rbx + RQ.path + 8], rax
    add rsp, 8
    pop r12
    pop rbx
    ret

; request_token_cookie(rq): the token this page was unlocked with
request_token_cookie:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov rdi, [rbx + RQ.id + 8]
    add rdi, 32
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL "zipline_request_"
    SBM [rbx + RQ.id], [rbx + RQ.id + 8]
    mov rdi, [r12 + SB.ptr]
    mov rsi, [r12 + SB.len]
    call get_cookie
    test rax, rax
    jz .out
    mov [rbx + RQ.token], rax
    mov [rbx + RQ.token + 8], rdx
    ; upstream's public route reads it from this header
    lea rdi, [h_request_token]
    mov esi, h_request_token_len
    mov rcx, rdx
    mov rdx, rax
    call http_override
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; set_request_cookies(rq, token, len): this page's, and the one upstream sets
; for its API, which the download of the files reads
set_request_cookies:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rdi, [rbx + RQ.path + 8]
    add rdi, r13
    add rdi, [rbx + RQ.id + 8]
    add rdi, 256
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "zipline_request_"
    SBM [rbx + RQ.id], [rbx + RQ.id + 8]
    SBL "="
    SBM r12, r13
    SBL "; Max-Age=7200; Path="
    SBM [rbx + RQ.path], [rbx + RQ.path + 8]
    SBL "; HttpOnly; SameSite=Strict"
    cmp qword [st_return_https], 0
    je .first
    SBL "; Secure"
.first:
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    mov rdx, [r14 + SB.ptr]
    mov rcx, [r14 + SB.len]
    call res_header
    mov rdi, [rbx + RQ.id + 8]
    add rdi, r13
    add rdi, 256
    call sb_new
    mov r14, rax
    mov rdi, rax
    mov rsi, [rbx + RQ.id]
    mov rdx, [rbx + RQ.id + 8]
    mov rcx, r12
    mov r8, r13
    call request_cookie
    lea rdi, [h_set_cookie]
    mov esi, h_set_cookie_len
    mov rdx, [r14 + SB.ptr]
    mov rcx, [r14 + SB.len]
    call res_header
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; translated(key, len): it becomes the page's error
translated:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call page_lang
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    mov rcx, -1
    call i18n_get
    mov [message], rax
    mov [message + 8], rdx
    add rsp, 8
    pop r12
    pop rbx
    ret

; request_page(rq): the page, with `message` and rq.status
request_page:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    CALL_API api_request_public, [rbx + RQ.slug], [rbx + RQ.slug + 8]
    cmp rax, 400
    jae .refused
    mov rdi, [api_body + 8]
    add rdi, [rbx + RQ.path + 8]
    add rdi, 4096
    call data_begin
    mov rdi, [api_body]
    mov rsi, [api_body + 8]
    call splice
    TEXT "path", [rbx + RQ.path], [rbx + RQ.path + 8]

    ; locked: it has a password and this browser has no good token
    lea rdi, [k_open]
    mov esi, k_open_len
    call reply_member
    mov r12, rax                    ; open?
    xor r13d, r13d                  ; locked
    lea rdi, [k_protected_request]
    mov esi, k_protected_request_len
    call reply_member
    test rax, rax
    jz .unlocked
    mov rdi, [rbx + RQ.token]
    mov rsi, [rbx + RQ.token + 8]
    lea rdx, [type_file_request]
    mov ecx, type_file_request_len
    mov r8, [rbx + RQ.id]
    mov r9, [rbx + RQ.id + 8]
    call access_ok
    test eax, eax
    jnz .unlocked
    mov r13d, 1
    TRUE "locked"
    jmp .dated
.unlocked:
    test r12, r12
    jz .dated
    TRUE "uploadable"
    mov edi, 64
    call sb_new
    mov r14, rax
    mov rdi, rax
    mov rsi, [st_max_file_size]
    call bytes_text
    TEXT "size", [r14 + SB.ptr], [r14 + SB.len]

.dated:
    ; "2026-01-31T13:45:00.000Z" as the pages write it
    lea rdi, [k_expires_at]
    mov esi, k_expires_at_len
    call reply_member
    test rax, rax
    jz .paged
    cmp rdx, 16
    jb .paged
    mov r14, rax
    mov edi, 32
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBM r14, 10
    SBL " "
    lea rsi, [r14 + 11]
    mov edx, 5
    call sb_put
    SBL " UTC"
    TEXT "date", [r15 + SB.ptr], [r15 + SB.len]

.paged:
    lea rdi, [q_page]
    mov esi, q_page_len
    call query_get
    mov r14d, 1
    test rax, rax
    jz .current
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    jle .current
    mov r14, rax
.current:
    cmp r14, 1
    jbe .next
    lea r15, [r14 - 1]
    NUMBER "prev", r15
.next:
    lea rdi, [k_files_pages]
    mov esi, k_files_pages_len
    call reply_member
    test rax, rax
    jz .sent
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    cmp r14, rax
    jge .sent
    lea r15, [r14 + 1]
    NUMBER "next", r15
.sent:
    lea rdi, [q_sent]
    mov esi, q_sent_len
    call query_get
    test rax, rax
    jz .send
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    jle .send
    mov r14, rax
    NUMBER "count", r14
.send:
    SEND_PAGE request, [rbx + RQ.status]
    jmp .out
.refused:
    ERROR_PAGE rax, a_dashboard
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; page_request(slug, len): GET and POST <file requests route>/:slug
FUNC page_request
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, RQ_size
    mov r12, rdi
    mov r13, rsi
    call page_start
    cmp qword [st_features_file_requests], 0
    je .missing
    mov rdi, r12
    mov rsi, r13
    call storable
    test eax, eax
    jz .missing
    mov [rsp + RQ.slug], r12
    mov [rsp + RQ.slug + 8], r13
    xor eax, eax
    mov [rsp + RQ.token], rax
    mov [rsp + RQ.token + 8], rax
    mov qword [rsp + RQ.status], 200
    DBP 0, r12, r13
    DBCALL db_text, sql_page_request, 1
    test rax, rax
    js .internal
    jz .missing
    mov r14, rax
    mov r15, rdx
    lea rdi, [rdx + 8]
    call ralloc
    mov rdi, rax
    mov rsi, r14
    mov rdx, r15
    mov r14, rax
    call mem_copy
    mov [rsp + RQ.id], r14
    mov [rsp + RQ.id + 8], r15
    mov rdi, rsp
    call request_path
    mov rdi, rsp
    call request_token_cookie
    cmp qword [req_method_post], 0
    je .show

    ; files, or the password
    lea rdi, [v_form_type]
    mov esi, v_form_type_len
    call content_type_is
    test eax, eax
    jnz .unlock
    call same_origin
    test eax, eax
    jz .out
    lea rdi, [h_request]
    mov esi, h_request_len
    mov rdx, [rsp + RQ.id]
    mov rcx, [rsp + RQ.id + 8]
    call http_override
    mov qword [upload_form], 1
    CALL_API api_upload
    mov qword [upload_form], 0
    cmp rax, 400
    jae .failed
    ; show how many arrived, on an address that can be loaded again
    mov rdi, [req_arena]
    mov rsi, [api_body]
    mov rdx, [api_body + 8]
    call json_parse
    mov r14d, 1
    test rax, rax
    js .arrived
    mov rdi, rax
    STRING rsi, edx, "files"
    call json_get
    test rax, rax
    jz .arrived
    mov r14, [rax + JSON.len]
.arrived:
    mov rdi, [rsp + RQ.path + 8]
    add rdi, 48
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBM [rsp + RQ.path], [rsp + RQ.path + 8]
    SBL "?sent="
    mov rsi, r14
    call sb_put_u64
    mov rdi, [r15 + SB.ptr]
    mov rsi, [r15 + SB.len]
    call redirect
    jmp .out
.failed:
    mov [rsp + RQ.status], rax
    jmp .show

.unlock:
    call form_post
    test eax, eax
    jz .out
    FIELD f_password
    test rdx, rdx
    jnz .typed
    lea rdi, [k_password_required]
    mov esi, k_password_required_len
    call translated
    mov qword [rsp + RQ.status], 400
    jmp .show
.typed:
    mov r14, rax
    mov r15, rdx
    ; the same count as POST /api/file-request/:id
    mov edi, 9
    mov esi, 10
    mov edx, 1
    xor ecx, ecx
    call rate_check
    test eax, eax
    jz .slow
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call unlock_request
    test rax, rax
    jz .wrong
    mov rsi, rax
    mov rdi, rsp
    call set_request_cookies
    mov rdi, [rsp + RQ.path]
    mov rsi, [rsp + RQ.path + 8]
    call redirect
    jmp .out
.wrong:
    cmp ecx, 9000
    je .internal
    mov qword [rsp + RQ.status], 403
    cmp ecx, 3005
    jne .show                       ; closed: the page says so itself
    lea rdi, [k_password_invalid]
    mov esi, k_password_invalid_len
    call translated
    jmp .show
.slow:
    call reset_response
    lea rax, [m_slow_down]
    mov [message], rax
    mov qword [message + 8], m_slow_down_len
    mov qword [rsp + RQ.status], 429
.show:
    mov rdi, rsp
    call request_page
    jmp .out
.missing:
    call not_found
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, RQ_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
