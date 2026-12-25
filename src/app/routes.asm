; Request routing (src/server/startup/routes.ts). A handler is called with the
; decoded path parameter in (rdi, rsi) and fills `response` itself.

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"

extern request, response
extern req_arena, req_query, req_query_len, ralloc, sb_new
extern reply_json, reply_text, reply_redirect, not_found, api_error, api_internal
extern sb_put, pct_decode, pct_encode, mem_eq
extern http_reset, settings_sync
extern page_login, page_setup, page_logout, page_home, page_files, page_files_bulk
extern page_file, page_file_delete, page_file_favorite, page_upload_file
extern page_upload_text, page_urls, page_url, page_url_delete, page_settings
extern page_settings_profile, page_settings_token, page_settings_sessions, page_settings_oauth
extern page_settings_appearance, page_uploader, page_settings_mfa
extern st_css, st_js, st_theme_css, st_manifest, st_icon
extern st_view_css, st_view_js
extern db_ping, db_arena_ready, db_exec, db_q, db_params, cfg_db_enabled
extern st_healthcheck, st_robots, st_files_route, st_urls_route
extern api_setup_get, api_setup_post, api_login, api_logout, api_user_get
extern api_oauth_list, api_oauth_unlink, api_oauth_discord, api_oauth_github
extern api_oauth_google, api_oauth_oidc
extern api_token_get, api_token_patch, api_sessions_get, api_sessions_delete
extern api_upload, api_upload_partial, api_file_password
extern api_urls_create, api_urls_list, api_url_get, api_url_patch, api_url_delete
extern api_url_password, urls_route
extern api_requests_list, api_requests_create, api_requests_patch, api_requests_delete
extern api_request_public, api_request_password
extern api_request_export, api_request_public_export
extern page_request, st_file_requests_route
extern raw_serve, files_route, view_file, view_url, oembed
extern api_folders_list, api_folders_create, api_folder_get, api_folder_put
extern api_folder_patch, api_folder_delete
extern api_tags_list, api_tags_create, api_tag_get, api_tag_patch, api_tag_delete
extern api_users_list, api_users_create, api_user_one, api_user_edit, api_user_remove, api_user_tags
extern api_invites_create, api_invites_list, api_invite_get, api_invite_delete, api_invite_web
extern api_register, api_activity, api_avatar
extern api_settings_get, api_settings_patch
extern api_instance_stats, api_public_folder
extern api_clear_temp, api_zeros_list, api_zeros_clear, api_requery_size, api_thumbnails
extern api_server_public, api_server_web, api_themes, api_server_status, api_version
extern page_folders, page_folder, page_tags, page_requests, page_request_edit, page_metrics
extern page_users, page_user_edit, page_invites, page_server_settings, page_server_actions
extern page_public_folder, page_register, page_view_settings, page_exports, page_organise
extern api_server_export, api_server_import3, api_server_import4
extern api_folder_export, api_export_list, api_export_create, api_export_delete
extern api_incomplete_list, api_incomplete_delete
extern api_totp_get, api_totp_post, api_totp_delete, api_passkeys_get, api_passkey_options
extern api_passkey_post, api_passkey_delete, api_webauthn_options, api_webauthn_post
extern api_files_list, api_recent, api_stats, api_file_get, api_file_patch
extern api_file_raw, api_file_delete, api_files_bulk_patch, api_files_bulk_delete, api_user_patch

%define M_GET    1
%define M_POST   2
%define M_PATCH  4
%define M_DELETE 8
%define M_PUT    16
%define PARAM_MAX 1024

section .rodata
LSTR m_get, "GET"
LSTR m_head, "HEAD"
LSTR m_post, "POST"
LSTR m_patch, "PATCH"
LSTR m_delete, "DELETE"
LSTR m_put, "PUT"
LSTR body_pass, '{"pass":true}'
LSTR body_robots, {"User-Agent: *", 10, "Disallow: /"}
LSTR l_dashboard, "/dashboard"
LSTR l_raw, "/raw/"
LSTR n_dashboard, "dashboard"

SQL sql_is_url, `SELECT 1 FROM "Url" WHERE "code" = $1 OR "vanity" = $1 LIMIT 1`

; ROUTE method, pattern, handler: a ':' stands for one path segment
%macro ROUTE 3
section .rodata
%%pattern: db %2
%%len equ $ - %%pattern
section .data
    dq %1, %%pattern, %%len, %3
%endmacro
%define ROUTE_size 32

section .data
align 8
table:
    ROUTE M_GET,    "/api/healthcheck",            healthcheck
    ROUTE M_GET,    "/api/setup",                  api_setup_get
    ROUTE M_POST,   "/api/setup",                  api_setup_post
    ROUTE M_POST,   "/api/auth/login",             api_login
    ROUTE M_GET,    "/api/auth/logout",            api_logout
    ROUTE M_GET,    "/api/auth/webauthn/options",  api_webauthn_options
    ROUTE M_POST,   "/api/auth/webauthn",          api_webauthn_post
    ROUTE M_GET,    "/api/user/mfa/totp",          api_totp_get
    ROUTE M_POST,   "/api/user/mfa/totp",          api_totp_post
    ROUTE M_DELETE, "/api/user/mfa/totp",          api_totp_delete
    ROUTE M_GET,    "/api/user/mfa/passkey/options", api_passkey_options
    ROUTE M_GET,    "/api/user/mfa/passkey",       api_passkeys_get
    ROUTE M_POST,   "/api/user/mfa/passkey",       api_passkey_post
    ROUTE M_DELETE, "/api/user/mfa/passkey",       api_passkey_delete
    ROUTE M_GET,    "/api/auth/oauth",             api_oauth_list
    ROUTE M_DELETE, "/api/auth/oauth",             api_oauth_unlink
    ROUTE M_GET,    "/api/auth/oauth/discord",     api_oauth_discord
    ROUTE M_GET,    "/api/auth/oauth/github",      api_oauth_github
    ROUTE M_GET,    "/api/auth/oauth/google",      api_oauth_google
    ROUTE M_GET,    "/api/auth/oauth/oidc",        api_oauth_oidc
    ROUTE M_GET,    "/api/user",                   api_user_get
    ROUTE M_PATCH,  "/api/user",                   api_user_patch
    ROUTE M_GET,    "/api/user/recent",            api_recent
    ROUTE M_GET,    "/api/user/export",            api_export_list
    ROUTE M_POST,   "/api/user/export",            api_export_create
    ROUTE M_DELETE, "/api/user/export",            api_export_delete
    ROUTE M_GET,    "/api/user/stats",             api_stats
    ROUTE M_GET,    "/api/user/files",             api_files_list
    ROUTE M_PATCH,  "/api/user/files/transaction", api_files_bulk_patch
    ROUTE M_DELETE, "/api/user/files/transaction", api_files_bulk_delete
    ROUTE M_GET,    "/api/user/files/incomplete",  api_incomplete_list
    ROUTE M_DELETE, "/api/user/files/incomplete",  api_incomplete_delete
    ROUTE M_GET,    "/api/user/files/:",           api_file_get
    ROUTE M_GET,    "/api/user/files/:/raw",       api_file_raw
    ROUTE M_PATCH,  "/api/user/files/:",           api_file_patch
    ROUTE M_DELETE, "/api/user/files/:",           api_file_delete
    ROUTE M_GET,    "/api/user/folders",           api_folders_list
    ROUTE M_POST,   "/api/user/folders",           api_folders_create
    ROUTE M_GET,    "/api/user/folders/:/export",  api_folder_export
    ROUTE M_GET,    "/api/user/folders/:",         api_folder_get
    ROUTE M_PUT,    "/api/user/folders/:",         api_folder_put
    ROUTE M_PATCH,  "/api/user/folders/:",         api_folder_patch
    ROUTE M_DELETE, "/api/user/folders/:",         api_folder_delete
    ROUTE M_GET,    "/api/user/tags",              api_tags_list
    ROUTE M_POST,   "/api/user/tags",              api_tags_create
    ROUTE M_GET,    "/api/user/tags/:",            api_tag_get
    ROUTE M_PATCH,  "/api/user/tags/:",            api_tag_patch
    ROUTE M_DELETE, "/api/user/tags/:",            api_tag_delete
    ROUTE M_GET,    "/api/user/file-requests",     api_requests_list
    ROUTE M_POST,   "/api/user/file-requests",     api_requests_create
    ROUTE M_GET,    "/api/user/file-requests/:/export", api_request_export
    ROUTE M_PATCH,  "/api/user/file-requests/:",   api_requests_patch
    ROUTE M_DELETE, "/api/user/file-requests/:",   api_requests_delete
    ROUTE M_GET,    "/api/user/activity",          api_activity
    ROUTE M_GET,    "/api/user/avatar",            api_avatar
    ROUTE M_GET,    "/api/users",                  api_users_list
    ROUTE M_POST,   "/api/users",                  api_users_create
    ROUTE M_GET,    "/api/users/:",                api_user_one
    ROUTE M_PATCH,  "/api/users/:",                api_user_edit
    ROUTE M_DELETE, "/api/users/:",                api_user_remove
    ROUTE M_GET,    "/api/users/:/tags",           api_user_tags
    ROUTE M_GET,    "/api/auth/invites/web",       api_invite_web
    ROUTE M_GET,    "/api/auth/invites",           api_invites_list
    ROUTE M_POST,   "/api/auth/invites",           api_invites_create
    ROUTE M_GET,    "/api/auth/invites/:",         api_invite_get
    ROUTE M_DELETE, "/api/auth/invites/:",         api_invite_delete
    ROUTE M_POST,   "/api/auth/register",          api_register
    ROUTE M_GET,    "/api/server/settings",        api_settings_get
    ROUTE M_PATCH,  "/api/server/settings",        api_settings_patch
    ROUTE M_GET,    "/api/server/public",          api_server_public
    ROUTE M_GET,    "/api/server/settings/web",    api_server_web
    ROUTE M_GET,    "/api/server/themes",          api_themes
    ROUTE M_GET,    "/api/server/export",          api_server_export
    ROUTE M_POST,   "/api/server/import/v3",       api_server_import3
    ROUTE M_POST,   "/api/server/import/v4",       api_server_import4
    ROUTE M_GET,    "/api/server/status",          api_server_status
    ROUTE M_GET,    "/api/version",                api_version
    ROUTE M_GET,    "/api/stats",                  api_instance_stats
    ROUTE M_DELETE, "/api/server/clear_temp",      api_clear_temp
    ROUTE M_GET,    "/api/server/clear_zeros",     api_zeros_list
    ROUTE M_DELETE, "/api/server/clear_zeros",     api_zeros_clear
    ROUTE M_POST,   "/api/server/requery_size",    api_requery_size
    ROUTE M_POST,   "/api/server/thumbnails",      api_thumbnails
    ROUTE M_GET,    "/api/file-request/:/export",   api_request_public_export
    ROUTE M_GET,    "/api/file-request/:",         api_request_public
    ROUTE M_POST,   "/api/file-request/:",         api_request_password
    ROUTE M_GET,    "/api/server/folder/:",        api_public_folder
    ROUTE M_GET,    "/api/user/token",             api_token_get
    ROUTE M_PATCH,  "/api/user/token",             api_token_patch
    ROUTE M_GET,    "/api/user/sessions",          api_sessions_get
    ROUTE M_DELETE, "/api/user/sessions",          api_sessions_delete
    ROUTE M_POST,   "/api/upload",                 api_upload
    ROUTE M_POST,   "/api/upload/partial",         api_upload_partial
    ROUTE M_GET,    "/api/user/urls",              api_urls_list
    ROUTE M_POST,   "/api/user/urls",              api_urls_create
    ROUTE M_GET,    "/api/user/urls/:",            api_url_get
    ROUTE M_PATCH,  "/api/user/urls/:",            api_url_patch
    ROUTE M_DELETE, "/api/user/urls/:",            api_url_delete
    ROUTE M_POST,   "/api/user/urls/:/password",   api_url_password
    ROUTE M_POST,   "/api/user/files/:/password",  api_file_password
    ROUTE M_GET | M_POST, "/auth/login",           page_login
    ROUTE M_GET | M_POST, "/auth/setup",           page_setup
    ROUTE M_POST,   "/auth/logout",                page_logout
    ROUTE M_GET,    "/dashboard",                  page_home
    ROUTE M_GET,    "/dashboard/files",            page_files
    ROUTE M_POST,   "/dashboard/files/bulk",       page_files_bulk
    ROUTE M_GET | M_POST, "/dashboard/files/:",    page_file
    ROUTE M_POST,   "/dashboard/files/:/delete",   page_file_delete
    ROUTE M_POST,   "/dashboard/files/:/favorite", page_file_favorite
    ROUTE M_GET | M_POST, "/dashboard/upload/file", page_upload_file
    ROUTE M_GET | M_POST, "/dashboard/upload/text", page_upload_text
    ROUTE M_GET | M_POST, "/dashboard/urls",       page_urls
    ROUTE M_GET | M_POST, "/dashboard/urls/:",     page_url
    ROUTE M_POST,   "/dashboard/urls/:/delete",    page_url_delete
    ROUTE M_GET,    "/dashboard/settings",         page_settings
    ROUTE M_POST,   "/dashboard/settings/profile", page_settings_profile
    ROUTE M_POST,   "/dashboard/settings/token",   page_settings_token
    ROUTE M_POST,   "/dashboard/settings/sessions", page_settings_sessions
    ROUTE M_POST,   "/dashboard/settings/oauth",  page_settings_oauth
    ROUTE M_POST,   "/dashboard/settings/appearance", page_settings_appearance
    ROUTE M_GET,    "/dashboard/settings/uploader", page_uploader
    ROUTE M_GET | M_POST, "/dashboard/settings/mfa", page_settings_mfa
    ROUTE M_GET | M_POST, "/dashboard/folders",    page_folders
    ROUTE M_GET | M_POST, "/dashboard/folders/:",  page_folder
    ROUTE M_GET | M_POST, "/dashboard/tags",       page_tags
    ROUTE M_GET | M_POST, "/dashboard/requests",   page_requests
    ROUTE M_GET | M_POST, "/dashboard/requests/:", page_request_edit
    ROUTE M_GET,    "/dashboard/metrics",          page_metrics
    ROUTE M_GET | M_POST, "/dashboard/files/:/organise", page_organise
    ROUTE M_GET | M_POST, "/dashboard/settings/view", page_view_settings
    ROUTE M_GET | M_POST, "/dashboard/settings/exports", page_exports
    ROUTE M_GET | M_POST, "/dashboard/admin/users", page_users
    ROUTE M_GET | M_POST, "/dashboard/admin/users/:", page_user_edit
    ROUTE M_GET | M_POST, "/dashboard/admin/invites", page_invites
    ROUTE M_GET | M_POST, "/dashboard/admin/settings", page_server_settings
    ROUTE M_GET | M_POST, "/dashboard/admin/actions", page_server_actions
    ROUTE M_GET | M_POST, "/auth/register",        page_register
    ROUTE M_GET,    "/folder/:",                   page_public_folder
    ROUTE M_GET,    "/assets/app.css",             st_css
    ROUTE M_GET,    "/assets/app.js",              st_js
    ROUTE M_GET,    "/assets/theme.css",           st_theme_css
    ROUTE M_GET,    "/assets/view.css",            st_view_css
    ROUTE M_GET,    "/assets/view.js",             st_view_js
    ROUTE M_GET,    "/oembed",                     oembed
    ROUTE M_GET,    "/manifest.json",              st_manifest
    ROUTE M_GET,    "/favicon.ico",                st_icon
    ROUTE M_GET,    "/favicon-16x16.png",          st_icon
    ROUTE M_GET,    "/favicon-32x32.png",          st_icon
    ROUTE M_GET,    "/favicon-64x64.png",          st_icon
    ROUTE M_GET,    "/favicon-128x128.png",        st_icon
    ROUTE M_GET,    "/favicon-512x512.png",        st_icon
    ROUTE M_GET,    "/robots.txt",                 robots
    ROUTE M_GET,    "/",                           home
    ROUTE M_GET,    "/r/:",                        short_raw
    ROUTE M_GET,    "/raw/:",                      raw_serve
    ROUTE M_GET | M_POST, "/view/:",               view_file
    ROUTE M_GET | M_POST, "/view/url/:",           view_url
table_end:

section .bss align=8
global req_method_post
req_method_post: resq 1
path:        resq 1
path_len:    resq 1
method:      resq 1             ; M_*, 0 for any other
param:       resq 2             ; raw, then decoded

section .text

; ---------------------------------------------------------- small routes ----

healthcheck:
    cmp qword [st_healthcheck], 0
    je .off
    cmp qword [cfg_db_enabled], 0
    je .healthy
    call db_ping
    test rax, rax
    jnz .unhealthy
.healthy:
    mov edi, 200
    lea rsi, [body_pass]
    mov edx, body_pass_len
    jmp reply_json
.off:
    mov edi, 9002
    jmp api_error
.unhealthy:
    mov edi, 6003
    jmp api_error

robots:
    cmp qword [st_robots], 0
    je not_found
    mov edi, 200
    lea rsi, [body_robots]
    mov edx, body_robots_len
    jmp reply_text

home:
    mov edi, 301
    lea rsi, [l_dashboard]
    mov edx, l_dashboard_len
    jmp reply_redirect

; GET /r/:id -> 301 /raw/:id
short_raw:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    imul rdi, rsi, 3
    add rdi, 32
    call sb_new
    mov rbx, rax
    mov rdi, rax
    lea rsi, [l_raw]
    mov edx, l_raw_len
    call sb_put
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    mov edi, 301
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_redirect
    pop r13
    pop r12
    pop rbx
    ret

; root_entry(id, len): files and short URLs share "/"
root_entry:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rdi, rsi
    cmp rdi, n_dashboard_len
    jne .look
    mov rdi, r12
    mov esi, n_dashboard_len
    lea rdx, [n_dashboard]
    mov ecx, n_dashboard_len
    call mem_eq
    test eax, eax
    jnz .missing
.look:
    DBP 0, r12, r13
    DBCALL db_exec, sql_is_url, 1
    test rax, rax
    jnz .internal
    mov rdi, r12
    mov rsi, r13
    cmp qword [db_q + PGQ.nrows], 0
    je .file
    call urls_route
    jmp .out
.file:
    call files_route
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

; -------------------------------------------------------------- matching ----

; match(pattern, len) -> 1 | 0, with the raw segment in `param`
match:
    mov r8, [path]
    mov r9, r8
    add r9, [path_len]              ; end of the path
    lea r10, [rdi + rsi]            ; end of the pattern
    mov qword [param], 0
    mov qword [param + 8], 0
.next:
    cmp rdi, r10
    jae .end
    cmp byte [rdi], ':'
    je .segment
    cmp r8, r9
    jae .no
    mov al, [r8]
    cmp al, [rdi]
    jne .no
    inc rdi
    inc r8
    jmp .next
.segment:
    mov r11, r8
.scan:
    cmp r8, r9
    jae .scanned
    cmp byte [r8], '/'
    je .scanned
    inc r8
    jmp .scan
.scanned:
    mov rax, r8
    sub rax, r11
    jz .no
    mov [param], r11
    mov [param + 8], rax
    inc rdi
    jmp .next
.end:
    cmp r8, r9
    jne .no
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; decode_param() -> 1 | 0: percent-decode `param` in place of the raw segment
decode_param:
    push rbx
    mov rdi, [param + 8]
    test rdi, rdi
    jz .yes
    cmp rdi, PARAM_MAX
    ja .no
    add rdi, 8
    call ralloc
    mov rbx, rax
    mov rdi, rax
    mov rsi, [param]
    mov rdx, [param + 8]
    xor ecx, ecx
    call pct_decode
    test rax, rax
    js .no
    mov [param], rbx
    mov [param + 8], rax
.yes:
    mov eax, 1
    pop rbx
    ret
.no:
    xor eax, eax
    pop rbx
    ret

; shared_root() -> ZF set when both public routes are "/"
shared_root:
    cmp qword [st_files_route + 8], 1
    jne .out
    cmp qword [st_urls_route + 8], 1
.out:
    ret

; prefixed(route, len) -> 1 when the path is "<route>/<segment>"
prefixed:
    push rbx
    push r12
    push r13
    mov rbx, rsi
    cmp rbx, 1                      ; "/" adds nothing
    jne .kept
    xor ebx, ebx
.kept:
    mov r12, rdi
    mov rax, [path_len]
    lea rcx, [rbx + 2]
    cmp rax, rcx
    jb .no
    mov rdi, [path]
    mov rsi, rbx
    mov rdx, r12
    mov rcx, rbx
    call mem_eq
    test eax, eax
    jz .no
    mov r8, [path]
    add r8, rbx
    cmp byte [r8], '/'
    jne .no
    inc r8
    mov rax, [path]
    add rax, [path_len]
    sub rax, r8                     ; length of the segment
    mov [param], r8
    mov [param + 8], rax
    xor ecx, ecx
.slash:
    cmp rcx, rax
    jae .yes
    cmp byte [r8 + rcx], '/'
    je .no
    inc rcx
    jmp .slash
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

; read_method(): set `method`, response.head_only and req_method_post
read_method:
    push rbx
    mov qword [req_method_post], 0
%macro METHOD 2
    mov rdi, [request + REQ.method_ptr]
    mov rsi, [request + REQ.method_len]
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    mov ebx, %2
    test eax, eax
    jnz .known
%endmacro
    METHOD m_get, M_GET
    METHOD m_post, M_POST
    METHOD m_patch, M_PATCH
    METHOD m_delete, M_DELETE
    METHOD m_put, M_PUT
    METHOD m_head, M_GET
    xor ebx, ebx
    jmp .done
.known:
    mov rax, [request + REQ.method_len]
    cmp rax, m_head_len             ; HEAD or POST
    jne .done
    cmp ebx, M_GET
    jne .done
    mov qword [response + RES.head_only], 1
.done:
    cmp ebx, M_POST
    jne .store
    mov qword [req_method_post], 1
.store:
    mov [method], rbx
    pop rbx
    ret

; route(arena)
FUNC route
    push rbx
    push r12
    push r13
    mov [req_arena], rdi
    call settings_sync
    call http_reset

    mov rax, [request + REQ.target_ptr]
    mov [path], rax
    mov rcx, [request + REQ.path_len]
    mov [path_len], rcx
    mov qword [req_query], 0
    mov qword [req_query_len], 0
    mov rdx, [request + REQ.target_len]
    sub rdx, rcx
    jbe .query_read
    lea rax, [rax + rcx + 1]        ; past '?'
    mov [req_query], rax
    dec rdx
    mov [req_query_len], rdx
.query_read:
    call read_method
    cmp qword [cfg_db_enabled], 0
    je .match
    call db_arena_ready
    test rax, rax
    js .internal

.match:
    lea rbx, [table]
.entry:
    lea rax, [table_end]
    cmp rbx, rax
    jae .public
    mov rax, [method]
    test [rbx], rax
    jz .skip
    mov rdi, [rbx + 8]
    mov rsi, [rbx + 16]
    call match
    test eax, eax
    jnz .found
.skip:
    add rbx, ROUTE_size
    jmp .entry
.found:
    mov rbx, [rbx + 24]
    jmp .call

    ; the configurable routes of files and short URLs
.public:
    ; "<file requests route>/<id or vanity>", which also takes the page's forms
    cmp qword [st_file_requests_route + 8], 1
    jbe .files_and_urls
    test qword [method], M_GET | M_POST
    jz .files_and_urls
    mov rdi, [st_file_requests_route]
    mov rsi, [st_file_requests_route + 8]
    call prefixed
    lea rbx, [page_request]
    test eax, eax
    jnz .call
.files_and_urls:
    cmp qword [method], M_GET
    jne .missing
    call shared_root
    jne .separate
    mov rdi, [st_files_route]
    mov esi, 1
    call prefixed
    lea rbx, [root_entry]
    test eax, eax
    jnz .call
    jmp .missing
.separate:
    ; a route under a prefix is tried before one at the root
    lea r12, [st_files_route]
    lea r13, [files_route]
    lea rbx, [urls_route]
    cmp qword [st_files_route + 8], 1
    jne .first
    lea r12, [st_urls_route]
    lea r13, [urls_route]
    lea rbx, [files_route]
.first:
    mov rdi, [r12]
    mov rsi, [r12 + 8]
    call prefixed
    test eax, eax
    jz .second
    mov rbx, r13
    jmp .call
.second:
    lea rax, [st_files_route]
    cmp r12, rax
    lea r12, [st_urls_route]
    je .try
    lea r12, [st_files_route]
.try:
    mov rdi, [r12]
    mov rsi, [r12 + 8]
    call prefixed
    test eax, eax
    jz .missing

.call:
    call decode_param
    test eax, eax
    jz .missing
    mov rdi, [param]
    mov rsi, [param + 8]
    call rbx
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
