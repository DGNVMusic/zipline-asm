; GET /api/version (src/lib/version): ask GitHub whether this build is current.
; The answers are read by PostgreSQL; the result is kept for six hours.
;
; ZIPLINE_GITHUB_API_URL replaces the repository's API address, for the tests.

%include "macros.inc"
%include "structs.inc"
%include "app.inc"
%include "db.inc"
%include "client.inc"

extern auth_require, user, api_error, reply_json_db, sb_new, sb_put, sb_putc, json_escape
extern db_text, db_params, env_get, http_fetch, mem_copy, mem_eq, time_now, find_byte
extern net_error, net_error_len, log_begin, log_msg, log_end
extern st_features_version_checking

%define CACHE_SECONDS (6 * 60 * 60)
%define VERSION_SHA   40

section .rodata
LSTR default_api, "https://api.github.com/repos/diced/zipline"
LSTR p_release, "/releases/latest"
LSTR p_tags, "/tags?per_page=100"
LSTR p_commits, "/commits?per_page=1"
LSTR p_runs_a, "/commits/"
LSTR p_runs_b, "/check-runs"
LSTR n_api, "ZIPLINE_GITHUB_API_URL"
LSTR n_token, "ZIPLINE_GITHUB_TOKEN"
LSTR n_sha, "ZIPLINE_GIT_SHA"
LSTR v_unknown, "unknown"
LSTR v_version, "4.8.5"
LSTR h_accept, {"Accept: application/vnd.github.v3+json", 13, 10}
LSTR h_token, "Authorization: token "
LSTR m_get, "GET"
LSTR log_name, "version"
LSTR m_failed, "failed to check for updates"
LSTR m_status, "GitHub refused a request"
LSTR m_needs_commits, "commits"

%define MATCH(a, b) `(length(`, a, `) >= 7 AND length(`, b, `) >= 7 AND (starts_with(lower(`, a, \
    `), lower(`, b, `)) OR starts_with(lower(`, b, `), lower(`, a, `))))`
%define REPO `https://github.com/diced/zipline`
; $1 latest release, $2 tags, $3 version, $4 sha or ""
%define COMMON `WITH x AS (SELECT $1::jsonb->>'tag_name' AS latest, $2::jsonb AS tags, `, \
    `'v' || ltrim($3::text, 'v') AS expected, NULLIF($4::text, '') AS sha) `

SQL sql_release, COMMON, `, r AS (SELECT x.*, (SELECT t FROM jsonb_array_elements(x.tags) `, \
    `WITH ORDINALITY a(t, i) WHERE CASE WHEN x.sha IS NULL THEN t->>'name' = x.expected ELSE `, \
    MATCH(`t->'commit'->>'sha'`, `x.sha`), ` END ORDER BY i LIMIT 1) AS tag FROM x) `, \
    `SELECT CASE WHEN latest IS NULL THEN NULL WHEN tag IS NOT NULL THEN json_build_object(`, \
    `'isUpstream', false, 'isRelease', true, 'isLatest', latest = tag->>'name', `, \
    `'version', json_build_object('tag', tag->>'name', 'sha', tag->'commit'->>'sha', 'url', `, \
    `'`, REPO, `/releases/' || (tag->>'name')), 'latest', json_build_object('tag', latest, `, \
    `'url', '`, REPO, `/releases/' || latest))::text WHEN sha IS NULL THEN NULL `, \
    `ELSE 'commits' END FROM r`

SQL sql_commit_sha, `SELECT $1::jsonb->0->>'sha'`

; .. and $5 the newest commit, $6 its check runs
SQL sql_upstream, COMMON, `SELECT json_build_object('isUpstream', true, 'isRelease', false, `, \
    `'isLatest', `, MATCH(`$5::text`, `sha`), `, 'version', json_build_object('tag', COALESCE((`, \
    `SELECT t->>'name' FROM jsonb_array_elements(tags) t WHERE t->>'name' = expected LIMIT 1), `, \
    `expected), 'sha', sha, 'url', '`, REPO, `/commit/' || sha), 'latest', json_build_object(`, \
    `'tag', latest, 'url', '`, REPO, `/releases/' || latest, 'commit', json_build_object(`, \
    `'sha', $5::text, 'url', '`, REPO, `/commit/' || $5::text, 'pull', COALESCE((SELECT `, \
    `run->>'status' = 'completed' AND run->>'conclusion' = 'success' FROM jsonb_array_elements(`, \
    `$6::jsonb->'check_runs') WITH ORDINALITY a(run, i) WHERE run->>'name' = 'amend-builds' `, \
    `ORDER BY i LIMIT 1), false))))::text FROM x WHERE latest IS NOT NULL`

section .bss align=16
cache_at:   resq 1
cache_len:  resq 1
cache:      resb 16384
fetch:      resb FETCH_size
url:        resb 2048
headers:    resb 1024
sha:        resq 2                      ; pointer, length
release:    resq 2
tags:       resq 2
commits:    resq 2
runs:       resq 2
latest:     resq 2
buf_release: resb 128 << 10
buf_tags:    resb 512 << 10
buf_commits: resb 512 << 10
buf_runs:    resb 2 << 20

section .text

; append(rsi = bytes, rdx = length) at r15, which advances
%macro APPEND 2
    mov rdi, r15
    mov rsi, %1
    mov rdx, %2
    call mem_copy
    mov r15, rax
%endmacro
%macro APPENDS 1
    lea rsi, [%1]
    mov rdi, r15
    mov edx, %1_len
    call mem_copy
    mov r15, rax
%endmacro

; get(rsi = path, rdx = length, rdi = buffer, rcx = capacity, r8 = result pair)
;   -> 0 | -errno
get:
    push r12
    push r13
    push r14
    push r15
    push rbx
    mov r12, rsi
    mov r13, rdx
    mov r14, r8
    mov [fetch + FETCH.out], rdi
    mov [fetch + FETCH.out_cap], rcx

    lea rdi, [n_api]
    mov esi, n_api_len
    call env_get
    test rax, rax
    jnz .base
    lea rax, [default_api]
    mov edx, default_api_len
.base:
    mov rcx, rdx
    add rcx, r13
    cmp rcx, 2048
    ja .bad
    lea r15, [url]
    APPEND rax, rdx
    APPEND r12, r13
    lea rax, [url]
    mov [fetch + FETCH.url], rax
    sub r15, rax
    mov [fetch + FETCH.url_len], r15

    lea r15, [headers]
    APPENDS h_accept
    lea rdi, [n_token]
    mov esi, n_token_len
    call env_get
    test rax, rax
    jz .send
    cmp rdx, 900
    ja .send
    mov r12, rax
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    mov edx, 13
    call find_byte
    test rax, rax
    jns .send
    mov rdi, r12
    mov rsi, r13
    mov edx, 10
    call find_byte
    test rax, rax
    jns .send
    APPENDS h_token
    APPEND r12, r13
    mov word [r15], 0x0a0d
    add r15, 2
.send:
    lea rax, [headers]
    mov [fetch + FETCH.headers], rax
    sub r15, rax
    mov [fetch + FETCH.headers_len], r15
    lea rax, [m_get]
    mov [fetch + FETCH.method], rax
    mov qword [fetch + FETCH.method_len], m_get_len
    mov qword [fetch + FETCH.body], 0
    mov qword [fetch + FETCH.timeout], 10
    mov qword [fetch + FETCH.redirects], 20
    lea rdi, [fetch]
    call http_fetch
    test rax, rax
    js .unreachable
    sub rax, 200
    cmp rax, 99
    ja .refused
    mov rax, [fetch + FETCH.out]
    mov [r14], rax
    mov rax, [fetch + FETCH.out_len]
    mov [r14 + 8], rax
    xor eax, eax
    jmp .out
.unreachable:
    mov rsi, [net_error]
    mov rdx, [net_error_len]
    call report
    jmp .bad
.refused:
    lea rsi, [m_status]
    mov edx, m_status_len
    call report
.bad:
    mov rax, -EIO
.out:
    pop rbx
    pop r15
    pop r14
    pop r13
    pop r12
    ret

; report(rsi = message, rdx = length)
report:
    push r12
    push r13
    sub rsp, 8
    mov r12, rsi
    mov r13, rdx
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, r12
    mov rsi, r13
    call log_msg
    call log_end
    add rsp, 8
    pop r13
    pop r12
    ret

; PARAM index, pair
%macro PARAM 2
    DBP %1, [%2], [%2 + 8]
%endmacro

; GET name, path, path length, buffer, capacity
%macro GET 5
    mov rsi, %2
    mov rdx, %3
    lea rdi, [%4]
    mov ecx, %5
    lea r8, [%1]
    call get
    test rax, rax
    jnz .failed
%endmacro

; refresh() -> rax = the data as JSON text (0 on failure), rdx = length
refresh:
    push r12
    push r13
    sub rsp, 8
    lea rax, [p_release]
    GET release, rax, p_release_len, buf_release, 128 << 10
    lea rax, [p_tags]
    GET tags, rax, p_tags_len, buf_tags, 512 << 10
    PARAM 0, release
    PARAM 1, tags
    DBPS 2, "4.8.5"
    PARAM 3, sha
    DBCALL db_text, sql_release, 4
    test rax, rax
    jle .failed
    cmp rdx, m_needs_commits_len
    jne .out
    cmp byte [rax], 'c'
    jne .out

    lea rax, [p_commits]
    GET commits, rax, p_commits_len, buf_commits, 512 << 10
    PARAM 0, commits
    DBCALL db_text, sql_commit_sha, 1
    test rax, rax
    jle .failed
    cmp rdx, 64
    ja .failed
    mov [latest], rax
    mov [latest + 8], rdx
    ; /commits/<sha>/check-runs; the sha goes into a URL, so only hex
    mov r12, rax
    mov r13, rdx
    xor ecx, ecx
.hex:
    cmp rcx, r13
    jae .checked
    movzx eax, byte [r12 + rcx]
    inc rcx
    mov edx, eax
    sub edx, '0'
    cmp edx, 9
    jbe .hex
    or eax, 32
    sub eax, 'a'
    cmp eax, 5
    jbe .hex
    jmp .failed
.checked:
    sub rsp, 128
    lea rdi, [rsp]
    lea rsi, [p_runs_a]
    mov edx, p_runs_a_len
    call mem_copy
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call mem_copy
    mov rdi, rax
    lea rsi, [p_runs_b]
    mov edx, p_runs_b_len
    call mem_copy
    sub rax, rsp
    mov r13, rax
    mov rsi, rsp
    mov rdx, r13
    lea rdi, [buf_runs]
    mov ecx, 2 << 20
    lea r8, [runs]
    call get
    add rsp, 128
    test rax, rax
    jnz .failed
    PARAM 0, release
    PARAM 1, tags
    DBPS 2, "4.8.5"
    PARAM 3, sha
    PARAM 4, latest
    PARAM 5, runs
    DBCALL db_text, sql_upstream, 6
    test rax, rax
    jg .out
.failed:
    xor eax, eax
.out:
    add rsp, 8
    pop r13
    pop r12
    ret

FUNC api_version
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    cmp qword [st_features_version_checking], 0
    jne .allowed
    cmp qword [user + USER.role], ROLE_ADMIN
    jae .allowed
    mov edi, 9002
    call api_error
    jmp .out
.allowed:
    mov qword [sha], 0
    mov qword [sha + 8], 0
    lea rdi, [n_sha]
    mov esi, n_sha_len
    call env_get
    test rax, rax
    jz .known
    test rdx, rdx
    jz .known
    mov [sha], rax
    mov [sha + 8], rdx
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_unknown]
    mov ecx, v_unknown_len
    call mem_eq
    test eax, eax
    jz .known
    mov qword [sha], 0
    mov qword [sha + 8], 0
.known:
    mov r13d, 1                         ; cached
    call time_now
    mov rbx, rax
    cmp qword [cache_len], 0
    je .refresh
    sub rax, [cache_at]
    cmp rax, CACHE_SECONDS
    jb .reply
.refresh:
    xor r13d, r13d
    mov qword [cache_len], 0
    call refresh
    test rax, rax
    jz .unavailable
    cmp rdx, 16384
    ja .unavailable
    mov r12, rdx
    lea rdi, [cache]
    mov rsi, rax
    call mem_copy
    mov [cache_len], r12
    mov [cache_at], rbx
.reply:
    mov edi, 32768
    call sb_new
    mov r12, rax
%macro TEXT_ 1+
    STRING rsi, edx, %1
    mov rdi, r12
    call sb_put
%endmacro
    TEXT_ '{"data":'
    mov rdi, r12
    lea rsi, [cache]
    mov rdx, [cache_len]
    call sb_put
    TEXT_ ',"details":{"version":"4.8.5","sha":'
    cmp qword [sha], 0
    jne .sha
    TEXT_ 'null'
    jmp .cached
.sha:
    TEXT_ '"'
    mov rdi, r12
    mov rsi, [sha]
    mov rdx, [sha + 8]
    call json_escape
    TEXT_ '"'
.cached:
    test r13d, r13d
    jnz .was
    TEXT_ '},"cached":false}'
    jmp .send
.was:
    TEXT_ '},"cached":true}'
.send:
    mov edi, 200
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call reply_json_db
    jmp .out
.unavailable:
    lea rsi, [m_failed]
    mov edx, m_failed_len
    call report
    mov edi, 6001
    call api_error
.out:
    pop r13
    pop r12
    pop rbx
    ret
