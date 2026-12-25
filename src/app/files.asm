; Serving stored files (src/server/routes/raw/[id].ts, files.dy.ts and
; api/user/files/[id]/password.ts) and the access tokens of protected content
; (src/lib/accessToken.ts).

%include "macros.inc"
%include "structs.inc"
%include "http.inc"
%include "db.inc"
%include "app.inc"

extern response, res_header, res_close_file, peer_addr
extern ralloc, sb_new, req_arena, http_header, query_get, reply_json
extern api_error, api_error_msg, api_internal, not_found, reply_redirect
extern read_json, json_trimmed, json_parse, json_get, json_escape
extern sb_put, sb_put_u64, pct_encode, trim
extern mem_eq, mem_eq_nocase, mem_copy, parse_u64, time_now_ms, time_mono_ms
extern secret_encrypt, secret_decrypt, password_verify
extern sanitize_filename, data_path
extern ds_s3, ds_size, ds_open_range, ds_delete, thumbnail_serve
extern db_exec, db_q, db_params
extern log_begin, log_msg, log_kv, log_end
extern st_secret, st_extensionless, st_delete_max_views

%define TOKEN_LIFE_MS  (5 * 60 * 1000)
%define TOKEN_LIMIT    4096
%define VIEW_WINDOW_MS 5000
%define VIEW_SLOTS     4096             ; a power of two
%define SAFE_INTEGER   0x1fffffffffffff

; the columns of sql_file and sql_file_like
%define F_ID        0
%define F_NAME      1
%define F_TYPE      2
%define F_PASSWORD  3
%define F_ORIGINAL  4
%define F_EXPIRED   5
%define F_MAXVIEWS  6
%define F_VIEW      7
%define F_DISABLETEXT 8

%define FILE_SELECT `SELECT f."id", f."name", f."type", f."password", f."originalName", (f."deletesAt" <= now())::text, f."maxViews"::text, u."view"->>'enabled', u."view"->>'disableTextFiles' FROM "File" f LEFT JOIN "User" u ON u."id" = f."userId" `

section .rodata
LSTR log_name, "files"
LSTR msg_delete, "could not delete a file that is no longer available"
LSTR msg_bad_password, "invalid password for file"
LSTR k_file, "file"
LSTR thumbnail_prefix, ".thumbnail"
LSTR h_nosniff, "x-content-type-options"
LSTR v_nosniff, "nosniff"
LSTR h_csp, "content-security-policy"
LSTR v_sandbox, "sandbox"
LSTR h_cache, "cache-control"
LSTR v_nostore, "no-store"
LSTR h_range, "range"
LSTR h_content_range, "content-range"
LSTR h_accept, "accept-ranges"
LSTR v_bytes, "bytes"
LSTR h_disposition, "content-disposition"
LSTR v_attachment, "attachment;"
LSTR h_agent, "user-agent"
LSTR q_token, "token"
LSTR q_download, "download"
LSTR range_prefix, "bytes="
LSTR view_start, "bytes=0"
LSTR text_prefix, "text/"
LSTR octet_stream, "application/octet-stream"
LSTR v_true, "true"
LSTR k_password, "password"
LSTR k_type, "type"
LSTR k_id, "id"
LSTR k_expiry, "expiry"
LSTR type_file, "file"
LSTR p_view, "/view/"
dev_null:       db "/dev/null", 0

SQL sql_file, FILE_SELECT, `WHERE f."name" = $1 LIMIT 1`
SQL sql_file_like, FILE_SELECT, `WHERE f."name" LIKE $1 ORDER BY f."createdAt" DESC LIMIT 1`
SQL sql_count_limited, `UPDATE "File" SET "views" = "views" + 1, "updatedAt" = now() WHERE "id" = $1 AND "views" < "maxViews"`
SQL sql_count, `UPDATE "File" SET "views" = "views" + 1, "updatedAt" = now() WHERE "id" = $1`
SQL sql_delete_expired, `DELETE FROM "File" WHERE "id" = $1 AND "name" = $2 AND "deletesAt" <= now()`
SQL sql_delete_viewed, `DELETE FROM "File" WHERE "id" = $1 AND "name" = $2 AND "maxViews" > 0 AND "views" >= "maxViews"`
SQL sql_password, `SELECT "id", "name", "password" FROM "File" WHERE "id" = $1 OR "name" = $1 LIMIT 1`

section .bss align=8
token_life: resq 1
view_cache: resq 1              ; VIEW_SLOTS x { hash, time }, shared by workers
global serve_owner
serve_owner: resq 1             ; 1: the owner's preview, which is not a view
row:        resq 1

section .text

; CELL ptr_reg, len_reg, column   (from the row in rax)
%macro CELL 3
    mov %2, [rax + ROW_CELLS + (%3) * CELL_SIZE + 8]
    mov %1, [rax + ROW_CELLS + (%3) * CELL_SIZE]
%endmacro

; files_init() -> 0 | -errno: before the workers fork
FUNC files_init
    xor edi, edi
    mov esi, VIEW_SLOTS * 16
    mov edx, PROT_READ | PROT_WRITE
    mov r10d, MAP_SHARED | MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    SYSCALL SYS_mmap
    cmp rax, -4096
    ja .out
    mov [view_cache], rax
    xor eax, eax
.out:
    ret

; like_prefix(ptr, len) -> rax = a LIKE pattern for "<text>.%", rdx = length
like_prefix:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + rsi + 8]
    call ralloc
    xor ecx, ecx
    xor edx, edx
.next:
    cmp rcx, r12
    jae .done
    mov sil, [rbx + rcx]
    inc rcx
    cmp sil, '\'
    je .escape
    cmp sil, '%'
    je .escape
    cmp sil, '_'
    jne .store
.escape:
    mov byte [rax + rdx], '\'
    inc rdx
.store:
    mov [rax + rdx], sil
    inc rdx
    jmp .next
.done:
    mov word [rax + rdx], ".%"
    add rdx, 2
    add rsp, 8
    pop r12
    pop rbx
    ret

; find_file(name, len) -> rax = its row | 0 | -errno
; With extensionless URLs, a name without a dot finds the newest "name.*".
FUNC find_file
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    DBP 0, rbx, r12
    DBCALL db_exec, sql_file, 1
    test rax, rax
    jnz .out
    mov rax, [db_q + PGQ.first]
    test rax, rax
    jnz .out
    cmp qword [st_extensionless], 0
    je .out
    xor ecx, ecx
.dot:
    cmp rcx, r12
    jae .search
    cmp byte [rbx + rcx], '.'
    je .out
    inc rcx
    jmp .dot
.search:
    mov rdi, rbx
    mov rsi, r12
    call like_prefix
    DBP 0, rax, rdx
    DBCALL db_exec, sql_file_like, 1
    test rax, rax
    jnz .out
    mov rax, [db_q + PGQ.first]
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; --------------------------------------------------------- access tokens ----

; access_token(type, type_len, id, id_len) -> rax = token | 0, rdx = length
; access_token_for(type, type_len, id, id_len, milliseconds): another lifetime
; {"type":..,"id":..,"expiry":ms}, encrypted; valid for five minutes.
FUNC access_token
    mov r8d, TOKEN_LIFE_MS
FUNC access_token_for
    mov [token_life], r8
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    lea rdi, [rsi + rcx]
    imul rdi, rdi, 6
    add rdi, 96
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL `{"type":"`
    mov rsi, rbx
    mov rdx, r12
    call json_escape
    SBL `","id":"`
    mov rsi, r13
    mov rdx, r14
    call json_escape
    SBL `","expiry":`
    call time_now_ms
    mov rsi, [token_life]
    add rsi, rax
    mov rdi, r15
    call sb_put_u64
    SBL "}"
    mov rdi, [r15 + SB.len]
    lea rdi, [rdi + rdi + 64]
    call ralloc
    mov rbx, rax
    mov rdi, [r15 + SB.ptr]
    mov rsi, [r15 + SB.len]
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, rbx
    call secret_encrypt
    test rax, rax
    js .failed
    mov rdx, rax
    mov rax, rbx
    jmp .out
.failed:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; access_ok(token, len, type, type_len, id, id_len) -> 1 | 0
; A token that may be 0 (absent).
FUNC access_ok
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx                ; type
    mov r14, rcx
    mov r15, r8                 ; id
    mov rbp, r9
    test rbx, rbx
    jz .no
    cmp r12, TOKEN_LIMIT
    ja .no
    lea rdi, [r12 + 16]
    call ralloc
    mov [rsp], rax
    mov rdi, rbx
    mov rsi, r12
    mov rdx, [st_secret]
    mov rcx, [st_secret + 8]
    mov r8, rax
    call secret_decrypt
    test rax, rax
    js .no
    mov rdi, [req_arena]
    mov rsi, [rsp]
    mov rdx, rax
    call json_parse
    test rax, rax
    js .no
    cmp qword [rax + JSON.type], J_OBJECT
    jne .no
    mov rbx, rax

%macro STRING_IS 4                  ; member, len, expected, expected_len
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %2
    call json_get
    test rax, rax
    jz .no
    cmp qword [rax + JSON.type], J_STRING
    jne .no
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    mov rdx, %3
    mov rcx, %4
    call mem_eq
    test eax, eax
    jz .no
%endmacro
    STRING_IS k_type, k_type_len, r13, r14
    STRING_IS k_id, k_id_len, r15, rbp

    mov rdi, rbx
    lea rsi, [k_expiry]
    mov edx, k_expiry_len
    call json_get
    test rax, rax
    jz .no
    cmp qword [rax + JSON.type], J_NUMBER
    jne .no
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call parse_u64
    test rax, rax
    js .no
    mov rbx, rax
    call time_now_ms
    cmp rbx, rax
    jb .no
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; query_token_ok(type, type_len, id, id_len): ?token= grants access
FUNC query_token_ok
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    lea rdi, [q_token]
    mov esi, q_token_len
    call query_get
    mov rdi, rax
    mov rsi, rdx
    mov rdx, rbx
    mov rcx, r12
    mov r8, r13
    mov r9, r14
    call access_ok
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------ views ----

; fnv(hash, ptr, len) -> rax: FNV-1a, continuing from hash
fnv:
    mov rax, rdi
    mov rcx, 0x100000001b3
    test rdx, rdx
    jz .out
.next:
    movzx edi, byte [rsi]
    xor rax, rdi
    imul rax, rcx
    inc rsi
    dec rdx
    jnz .next
.out:
    ret

; view_is_new(file_id, len) -> 1 when this client has not been counted for the
; file in the last five seconds (and remember it now)
view_is_new:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rdi, 0xcbf29ce484222325
    lea rsi, [peer_addr + 4]        ; the address, not the port
    mov edx, 4
    call fnv
    mov rbx, rax
    lea rdi, [h_agent]
    mov esi, h_agent_len
    call http_header
    mov rdi, rbx
    mov rsi, rax
    call fnv
    mov rdi, rax
    mov rsi, r12
    mov rdx, r13
    call fnv
    or rax, 1                       ; 0 marks an empty slot
    mov rbx, rax
    call time_mono_ms
    mov rcx, rbx
    shr rcx, 1
    and ecx, VIEW_SLOTS - 1
    shl ecx, 4
    add rcx, [view_cache]
    cmp [rcx], rbx
    jne .new
    mov rdx, rax
    sub rdx, [rcx + 8]
    cmp rdx, VIEW_WINDOW_MS
    ja .new
    xor eax, eax
    jmp .out
.new:
    mov [rcx], rbx
    mov [rcx + 8], rax
    mov eax, 1
.out:
    pop r13
    pop r12
    pop rbx
    ret

; --------------------------------------------------------------- deleting ----

; delete_file(row, sql, sql_len): the record, then the data if it was deleted
delete_file:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rax, rbx
    CELL rcx, r8, F_ID
    DBP 0, rcx, r8
    mov rax, rbx                    ; DBP uses rax
    CELL rcx, r8, F_NAME
    DBP 1, rcx, r8
    mov rdi, r12
    mov rsi, r13
    mov edx, 2
    call db_exec
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.affected], 1
    jne .out
    mov rax, rbx
    CELL rdi, rsi, F_NAME
    cmp qword [ds_s3], 0
    je .local
    call ds_delete
    test rax, rax
    jz .out
    jmp .failed
.local:
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
    test rax, rax
    jz .out
    cmp rax, -ENOENT
    je .out
.failed:
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_delete]
    mov esi, msg_delete_len
    call log_msg
    mov rax, rbx
    lea rdi, [k_file]
    mov esi, k_file_len
    CELL rdx, rcx, F_NAME
    call log_kv
    call log_end
.out:
    pop r13
    pop r12
    pop rbx
    ret

; ------------------------------------------------------------------ range ----

; digits(rbx = cursor, r12 = end) -> rax = value, rcx = digits read
; A value past what JavaScript holds exactly gives rax = -1.
digits:
    xor eax, eax
    xor ecx, ecx
    xor r8d, r8d                    ; too large
    mov r9, SAFE_INTEGER
.next:
    cmp rbx, r12
    jae .done
    movzx edx, byte [rbx]
    sub edx, '0'
    cmp edx, 9
    ja .done
    inc rbx
    inc ecx
    test r8d, r8d
    jnz .next
    imul rax, rax, 10
    add rax, rdx
    cmp rax, r9
    jbe .next
    mov r8d, 1
    jmp .next
.done:
    test r8d, r8d
    jz .out
    mov rax, -1
.out:
    ret

; parse_range(header, len, size) -> rax = first, rdx = last | rax = -1
parse_range:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r13, rdx                    ; size
    test r13, r13
    jz .bad
    call trim
    cmp rdx, range_prefix_len
    jb .bad
    mov rbx, rax
    lea r12, [rax + rdx]
    mov rdi, rax
    mov esi, range_prefix_len
    lea rdx, [range_prefix]
    mov ecx, range_prefix_len
    call mem_eq_nocase
    test eax, eax
    jz .bad
    add rbx, range_prefix_len
    call digits
    mov r14, rax                    ; first
    mov r15d, ecx                   ; were there digits
    cmp rbx, r12
    jae .bad
    cmp byte [rbx], '-'
    jne .bad
    inc rbx
    call digits
    cmp rbx, r12
    jne .bad
    mov rdx, rax                    ; last
    test ecx, ecx
    jnz .have_last
    test r15d, r15d
    jz .bad                         ; "bytes=-"
    lea rdx, [r13 - 1]
.have_last:
    cmp rdx, -1
    je .bad
    cmp r14, -1
    je .bad
    test r15d, r15d
    jnz .from
    ; a suffix: the last rdx bytes
    test rdx, rdx
    jz .bad
    mov rax, r13
    sub rax, rdx
    mov ecx, 0
    cmovs rax, rcx
    lea rdx, [r13 - 1]
    jmp .out
.from:
    cmp r14, r13
    jae .bad
    cmp r14, rdx
    ja .bad
    lea rax, [r13 - 1]
    cmp rdx, rax
    cmova rdx, rax
    mov rax, r14
    jmp .out
.bad:
    mov rax, -1
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------- serving ----

; is_thumbnail(ptr, len) -> 1 | 0
is_thumbnail:
    xor eax, eax
    cmp rsi, thumbnail_prefix_len
    jb .out
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    jmp mem_eq_nocase
.out:
    ret

%define ST_MODE  24
%define ST_BYTES 48
%define STAT_BUF 160

struc SERVE
    .stat    resb STAT_BUF
    .first   resq 1
    .last    resq 1
    .ranged  resq 1
    .range   resq 2                 ; the Range header
    .token   resq 1
endstruc

; count_view(row, later_part) -> rax = 1 the file may be served | 0 its view
; limit is used up (and it is deleted, if so configured) | -1 failure
; A request for a later part of a file without a limit counts nothing.
FUNC count_view
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov rax, rbx
    CELL rdi, rsi, F_MAXVIEWS
    test rdi, rdi
    jz .unlimited
    call parse_u64
    test rax, rax
    jle .unlimited
    mov rax, rbx
    CELL rcx, r8, F_ID
    DBP 0, rcx, r8
    DBCALL db_exec, sql_count_limited, 1
    test rax, rax
    jnz .failed
    cmp qword [db_q + PGQ.affected], 1
    je .serve
    cmp qword [st_delete_max_views], 0
    je .gone
    mov rdi, rbx
    lea rsi, [sql_delete_viewed]
    mov edx, sql_delete_viewed_len
    call delete_file
.gone:
    xor eax, eax
    jmp .out
.unlimited:
    test r12, r12
    jnz .serve
    mov rax, rbx
    CELL rdi, rsi, F_ID
    call view_is_new
    test eax, eax
    jz .serve
    mov rax, rbx
    CELL rcx, r8, F_ID
    DBP 0, rcx, r8
    DBCALL db_exec, sql_count, 1    ; a failure is logged and serving goes on
.serve:
    mov eax, 1
    jmp .out
.failed:
    mov rax, -1
.out:
    pop r13
    pop r12
    pop rbx
    ret

; raw_serve(name, len): GET /raw/:id
FUNC raw_serve
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, SERVE_size + 8
    mov r12, rdi
    mov r13, rsi

    lea rdi, [h_nosniff]
    mov esi, h_nosniff_len
    lea rdx, [v_nosniff]
    mov ecx, v_nosniff_len
    call res_header
    lea rdi, [h_csp]
    mov esi, h_csp_len
    lea rdx, [v_sandbox]
    mov ecx, v_sandbox_len
    call res_header

    mov rdi, r12
    mov rsi, r13
    call sanitize_filename
    test eax, eax
    jz .missing
    mov rdi, r12
    mov rsi, r13
    call is_thumbnail
    test eax, eax
    jz .stored_file
    mov rdi, r12
    mov rsi, r13
    call thumbnail_serve
    jmp .out
.stored_file:
    mov rdi, r12
    mov rsi, r13
    call find_file
    test rax, rax
    js .internal
    jz .missing
    mov rbx, rax                    ; the row
    CELL rdi, rsi, F_NAME
    call is_thumbnail
    test eax, eax
    jz .visible
    lea rdi, [h_cache]
    mov esi, h_cache_len
    lea rdx, [v_nostore]
    mov ecx, v_nostore_len
    call res_header
    jmp .missing
.visible:
    mov rax, rbx
    CELL rdi, rsi, F_EXPIRED
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jz .not_expired
    mov rdi, rbx
    lea rsi, [sql_delete_expired]
    mov edx, sql_delete_expired_len
    call delete_file
    jmp .missing
.not_expired:
    mov rax, rbx
    CELL rdi, rsi, F_PASSWORD
    test rdi, rdi
    jz .open
    test rsi, rsi
    jz .open
    mov rax, rbx
    CELL rdx, rcx, F_ID
    lea rdi, [type_file]
    mov esi, type_file_len
    call query_token_ok
    test eax, eax
    jnz .open
    mov edi, 3018
    call api_error
    jmp .out

.open:
    mov rax, rbx
    CELL rdi, rsi, F_NAME
    cmp qword [ds_s3], 0
    je .open_file
    call ds_size
    cmp rax, -ENOENT
    je .missing
    test rax, rax
    js .internal
    mov r14, rax
    jmp .sized
.open_file:
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .missing
    ; from here the reply owns the descriptor; http_send closes it
    mov [response + RES.file_fd], rax
    mov rdi, rax
    lea rsi, [rsp + SERVE.stat]
    SYSCALL SYS_fstat
    test rax, rax
    js .internal
    mov eax, [rsp + SERVE.stat + ST_MODE]
    and eax, S_IFMT
    cmp eax, S_IFREG
    jne .missing
    mov r14, [rsp + SERVE.stat + ST_BYTES]

.sized:
    mov qword [rsp + SERVE.ranged], 0
    lea rdi, [h_range]
    mov esi, h_range_len
    call http_header
    mov [rsp + SERVE.range], rax
    mov [rsp + SERVE.range + 8], rdx
    test rax, rax
    jz .limits
    mov rdi, rax
    mov rsi, rdx
    mov rdx, r14
    call parse_range
    cmp rax, -1
    je .unsatisfiable
    mov [rsp + SERVE.first], rax
    mov [rsp + SERVE.last], rdx
    mov qword [rsp + SERVE.ranged], 1

.limits:
    cmp qword [serve_owner], 0
    jne .headers
    ; a later part of the file is not another view
    xor r12d, r12d
    mov rdi, [rsp + SERVE.range]
    test rdi, rdi
    jz .count
    mov r12d, 1
    cmp qword [rsp + SERVE.range + 8], view_start_len
    jb .count
    mov esi, view_start_len
    lea rdx, [view_start]
    mov ecx, view_start_len
    call mem_eq
    xor r12d, r12d
    test eax, eax
    setz r12b
.count:
    mov rdi, rbx
    mov rsi, r12
    call count_view
    test rax, rax
    js .internal
    jz .missing

.headers:
    ; content type; "text/*" is declared to be UTF-8
    mov rax, rbx
    CELL r12, r13, F_TYPE
    xor ecx, ecx
.check_type:
    cmp rcx, r13
    jae .type_checked
    movzx eax, byte [r12 + rcx]
    inc rcx
    cmp al, ' '
    jae .check_type
    xor r13d, r13d
.type_checked:
    test r13, r13
    jnz .have_type
    lea r12, [octet_stream]
    mov r13d, octet_stream_len
.have_type:
    cmp r13, text_prefix_len
    jb .typed
    mov rdi, r12
    mov esi, text_prefix_len
    lea rdx, [text_prefix]
    mov ecx, text_prefix_len
    call mem_eq
    test eax, eax
    jz .typed
    lea rdi, [r13 + 32]
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBM r12, r13
    SBL "; charset=utf-8"
    mov r12, [r15 + SB.ptr]
    mov r13, [r15 + SB.len]
.typed:
    mov [response + RES.ctype_ptr], r12
    mov [response + RES.ctype_len], r13

    lea rdi, [h_accept]
    mov esi, h_accept_len
    lea rdx, [v_bytes]
    mov ecx, v_bytes_len
    call res_header

    lea rdi, [q_download]
    mov esi, q_download_len
    call query_get
    xor ebp, ebp
    test rax, rax
    jz .disposition
    test rdx, rdx
    setnz bpl
.disposition:
    mov rax, rbx
    CELL r12, r13, F_ORIGINAL
    test r12, r12
    jz .anonymous
    test r13, r13
    jz .anonymous
    imul rdi, r13, 3
    add rdi, 64
    call sb_new
    mov r15, rax
    mov rdi, rax
    test ebp, ebp
    jz .inline
    SBL "attachment; "
.inline:
    SBL "filename*=utf-8''"
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    lea rdi, [h_disposition]
    mov esi, h_disposition_len
    mov rdx, [r15 + SB.ptr]
    mov rcx, [r15 + SB.len]
    call res_header
    jmp .body
.anonymous:
    test ebp, ebp
    jz .body
    lea rdi, [h_disposition]
    mov esi, h_disposition_len
    lea rdx, [v_attachment]
    mov ecx, v_attachment_len
    call res_header

.body:
    cmp qword [ds_s3], 0
    je .opened
    ; only now is the object fetched: the wanted bytes, into a descriptor of
    ; their own (a HEAD request needs no bytes, only a descriptor)
    cmp qword [response + RES.head_only], 0
    je .fetch
    mov edi, AT_FDCWD
    lea rsi, [dev_null]
    mov edx, O_RDONLY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    jmp .fetched
.fetch:
    mov rax, rbx
    CELL rdi, rsi, F_NAME
    xor edx, edx                    ; count 0: all of it
    xor ecx, ecx
    cmp qword [rsp + SERVE.ranged], 0
    je .whole
    mov rdx, [rsp + SERVE.first]
    mov rcx, [rsp + SERVE.last]
    sub rcx, rdx
    inc rcx
.whole:
    call ds_open_range
.fetched:
    test rax, rax
    js .internal
    mov [response + RES.file_fd], rax
.opened:
    cmp qword [rsp + SERVE.ranged], 0
    jne .partial
    mov qword [response + RES.file_off], 0
    mov [response + RES.file_len], r14
    jmp .out
.partial:
    mov rax, [rsp + SERVE.first]
    mov [response + RES.file_off], rax
    mov rcx, [rsp + SERVE.last]
    sub rcx, rax
    inc rcx
    mov [response + RES.file_len], rcx
    mov qword [response + RES.status], 206
    cmp qword [ds_s3], 0
    je .offset_kept
    mov qword [response + RES.file_off], 0
.offset_kept:
    mov edi, 96
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "bytes "
    mov rsi, [rsp + SERVE.first]
    call sb_put_u64
    SBL "-"
    mov rsi, [rsp + SERVE.last]
    call sb_put_u64
    SBL "/"
    mov rsi, r14
    call sb_put_u64
    jmp .content_range

.unsatisfiable:
    call res_close_file
    mov qword [response + RES.status], 416
    mov edi, 64
    call sb_new
    mov r15, rax
    mov rdi, rax
    SBL "bytes */"
    mov rsi, r14
    call sb_put_u64
.content_range:
    lea rdi, [h_content_range]
    mov esi, h_content_range_len
    mov rdx, [r15 + SB.ptr]
    mov rcx, [r15 + SB.len]
    call res_header
    jmp .out

.missing:
    call res_close_file
    call not_found
    jmp .out
.internal:
    call res_close_file
    call api_internal
.out:
    add rsp, SERVE_size + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

; view_redirect(name, len): 302 to /view/<name>
view_redirect:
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
    SBL "/view/"
    mov rsi, r12
    mov rdx, r13
    call pct_encode
    mov edi, 302
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_redirect
    pop r13
    pop r12
    pop rbx
    ret

; files_route(name, len): GET <files route>/:id
; Protected and viewable files go to their page, the rest are served.
FUNC files_route
    push rbx
    push r12
    push r13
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
    CELL rdi, rsi, F_PASSWORD
    test rdi, rdi
    jz .open
    test rsi, rsi
    jnz .view
.open:
    mov rax, rbx
    CELL rdi, rsi, F_TYPE
    cmp rsi, text_prefix_len
    jb .not_text
    mov esi, text_prefix_len
    lea rdx, [text_prefix]
    mov ecx, text_prefix_len
    call mem_eq
    test eax, eax
    jz .not_text
    mov rax, rbx
    CELL rdi, rsi, F_DISABLETEXT
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jnz .serve
    jmp .view
.not_text:
    mov rax, rbx
    CELL rdi, rsi, F_VIEW
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jz .serve
.view:
    mov rax, rbx
    CELL rdi, rsi, F_NAME
    call view_redirect
    jmp .out
.serve:
    mov rdi, r12
    mov rsi, r13
    call raw_serve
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

; check_file_password(id_or_name, len, password, password_len)
;   -> rax = token, rdx = its length, r8/r9 = the stored name
;      rax = 0, rcx = the error code: 4000 no such protected file,
;                     3005 wrong password, 9000 failure
FUNC check_file_password
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdx                    ; password
    mov r13, rcx
    DBP 0, rdi, rsi
    DBCALL db_exec, sql_password, 1
    mov ecx, 9000
    test rax, rax
    jnz .failed
    mov rbx, [db_q + PGQ.first]
    mov ecx, 4000
    test rbx, rbx
    jz .failed
    mov rax, rbx
    CELL r14, r15, 2
    test r14, r14
    jz .failed
    test r15, r15
    jz .failed
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    mov rcx, r15
    call password_verify
    mov ecx, 9000
    test rax, rax
    js .failed
    jz .wrong
    mov rax, rbx
    CELL rdx, rcx, 0
    lea rdi, [type_file]
    mov esi, type_file_len
    call access_token
    mov ecx, 9000
    test rax, rax
    jz .failed
    mov r8, [rbx + ROW_CELLS + CELL_SIZE]
    mov r9, [rbx + ROW_CELLS + CELL_SIZE + 8]
    jmp .out
.wrong:
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_bad_password]
    mov esi, msg_bad_password_len
    call log_msg
    mov rax, rbx
    lea rdi, [k_file]
    mov esi, k_file_len
    CELL rdx, rcx, 1
    call log_kv
    call log_end
    mov ecx, 3005
.failed:
    xor eax, eax
    xor edx, edx
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; reply_token(token, len): {"success":true,"token":...}
FUNC reply_token
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    lea rdi, [rsi + 64]
    call sb_new
    mov rbx, rax
    mov rdi, rax
    SBL `{"success":true,"token":"`
    SBM r12, r13                    ; hex and dots
    SBL `"}`
    mov edi, 200
    mov rsi, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    call reply_json
    pop r13
    pop r12
    pop rbx
    ret

; api_file_password(id, len): POST /api/user/files/:id/password
FUNC api_file_password
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call read_json
    test rax, rax
    jz .out
    mov rdi, rax
    lea rsi, [k_password]
    mov edx, k_password_len
    call json_trimmed
    cmp rax, 0
    je .schema
    cmp rax, -1
    je .schema
    push rax
    push rdx
    mov edi, 5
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
    call check_file_password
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
