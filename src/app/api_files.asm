; The signed-in user's files: /api/user/files, /api/user/recent and
; /api/user/stats (src/server/routes/api/user). Tags, folders and other users'
; lists belong to a later phase.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern auth_require, user, api_error, api_error_msg, api_internal
extern reply_json, reply_json_db, read_json, json_get, json_write, json_escape
extern query_get, ralloc, sb_new, sb_put, sb_putc, sb_put_u64
extern mem_eq, mem_eq_nocase, mem_copy, parse_u64, trim, pct_encode, fmt_u64
extern sanitize_filename, stem_len, normalize_mime, disabled_type, data_path
extern ds_s3, ds_rename, ds_delete
extern password_hash, raw_serve, serve_owner
extern db_exec, db_text, db_script, db_q, db_params
extern log_begin, log_msg, log_kv, log_end
extern st_files_route, st_urls_route, st_extensionless
extern st_disabled_types, st_disabled_default, st_features_file_requests

%define MAX_INT32 0x7fffffff

section .rodata
LSTR log_name, "files"
LSTR msg_updated, "file updated"
LSTR msg_deleted, "file deleted"
LSTR msg_bulk_deleted, "files deleted"
LSTR k_user, "user"
LSTR k_name, "name"
LSTR k_favorite, "favorite"
LSTR k_anonymous, "anonymous"
LSTR k_max_views, "maxViews"
LSTR k_password, "password"
LSTR k_original, "originalName"
LSTR k_type, "type"
LSTR k_tags, "tags"
LSTR k_files, "files"
LSTR k_folder, "folder"
LSTR k_disk, "delete_datasourceFiles"
LSTR q_page, "page"
LSTR q_perpage, "perpage"
LSTR q_filter, "filter"
LSTR q_favorite, "favorite"
LSTR q_sort, "sortBy"
LSTR q_order, "order"
LSTR q_field, "searchField"
LSTR q_query, "searchQuery"
LSTR q_id, "id"
LSTR q_folder, "folder"
LSTR q_request, "fileRequest"
LSTR q_take, "take"
LSTR v_true, "true"
LSTR v_false, "false"
LSTR v_dashboard, "dashboard"
LSTR v_none, "none"
LSTR v_all, "all"
LSTR v_asc, "asc"
LSTR v_desc, "desc"
LSTR v_tags, "tags"
LSTR v_superadmin, "SUPERADMIN"
LSTR v_admin, "ADMIN"
LSTR octet_stream, "application/octet-stream"
LSTR thumbnail_prefix, ".thumbnail"

; sortBy and searchField values are only ever taken from these.
%macro WORD 1
section .rodata
%%w: db %1
%%len equ $ - %%w
section .data
    dq %%w, %%len
%endmacro
section .data
align 8
sort_columns:
    WORD "createdAt"
    WORD "id"
    WORD "updatedAt"
    WORD "deletesAt"
    WORD "name"
    WORD "originalName"
    WORD "size"
    WORD "type"
    WORD "views"
    WORD "favorite"
sort_columns_end:
search_columns:
    WORD "name"
    WORD "originalName"
    WORD "type"
    WORD "id"
search_columns_end:

SQL sql_list_head, `SELECT json_build_object(`, FILE_FIELDS
SQL sql_list_password, `, 'password', f."password" IS NOT NULL`
SQL sql_list_from, `)::text, f."name" FROM "File" f`
SQL sql_count, `SELECT count(*) FROM "File" f`
SQL sql_where, ` WHERE f."userId" = $1 AND ($2 <> 'dashboard' OR f."type" LIKE 'image/%' `, \
    `OR f."type" LIKE 'video/%' OR f."type" LIKE 'audio/%' OR f."type" LIKE 'text/%') `, \
    `AND (NOT $3::boolean OR f."favorite") AND f."id" NOT IN (SELECT "metadata"->'file'->>'id' `, \
    `FROM "IncompleteFile" WHERE "userId" = $1 AND "status" <> 'COMPLETE') `, \
    `AND ($5::text IS NULL OR f."folderId" = $5) AND ($6::jsonb IS NULL OR NOT EXISTS (`, \
    `SELECT 1 FROM jsonb_array_elements_text($6::jsonb) w(id) WHERE NOT EXISTS (`, \
    `SELECT 1 FROM "_FileToTag" x WHERE x."A" = f."id" AND x."B" = w.id))) `, \
    `AND ($7::text IS NULL OR f."fileRequestId" = $7)`
; a file request of the user whose files are listed
SQL sql_own_request, `SELECT 1 FROM "FileRequest" WHERE "id" = $1 AND "userId" = $2`

; another user's files: $1 the user, $2 the caller, $3 the caller's role
SQL sql_may_list, `SELECT 1 FROM "User" u WHERE u."id" = $1 AND (u."id" = $2 `, \
    `OR ($3 = '2' AND u."role"::text <> 'SUPERADMIN') OR ($3 = '1' AND u."role"::text = 'USER'))`
SQL sql_may_folder, `SELECT 1 FROM "Folder" d JOIN "User" u ON u."id" = d."userId" WHERE d."id" = $1 `, \
    `AND (u."id" = $2 OR ($3 = '2' AND u."role"::text <> 'SUPERADMIN') OR ($3 = '1' AND u."role"::text = 'USER'))`
; the tags searched for: as a JSON array, how many, how many of them are the user's
SQL sql_wanted_tags, `WITH w AS (SELECT btrim(x, E' \t\r\n') AS id FROM unnest(string_to_array($1, ',')) x), `, \
    `n AS (SELECT id FROM w WHERE id <> '') SELECT COALESCE(jsonb_agg(id), '[]'::jsonb)::text, `, \
    `count(*)::text, (SELECT count(*) FROM "Tag" g WHERE g."userId" = $2 AND g."id" IN (SELECT id FROM n))::text FROM n`

; a file's new tags must all belong to its owner: $1 ids, $2 file, $3 caller
SQL sql_bad_tags, `SELECT 1 WHERE (SELECT count(*) FROM "Tag" g WHERE g."userId" = COALESCE((`, \
    `SELECT "userId" FROM "File" WHERE "id" = $2), $3) AND g."id" IN (SELECT jsonb_array_elements_text($1::jsonb))) `, \
    `<> jsonb_array_length($1::jsonb)`
SQL sql_untag, `DELETE FROM "_FileToTag" WHERE "A" = $1`
SQL sql_tag, `INSERT INTO "_FileToTag" ("A", "B") SELECT $1, x FROM jsonb_array_elements_text($2::jsonb) x `, \
    `ON CONFLICT DO NOTHING`
SQL sql_own_folder, `SELECT "name" FROM "Folder" WHERE "id" = $1 AND "userId" = $2`
SQL sql_bulk_move, `UPDATE "File" SET "folderId" = $2, "updatedAt" = now() `, \
    `WHERE "id" IN (SELECT jsonb_array_elements_text($1::jsonb)) AND "userId" = $3`
SQL sql_recent_tail, `)::text, f."name" FROM "File" f WHERE f."userId" = $1 ORDER BY f."createdAt" DESC LIMIT $2::bigint`

SQL sql_one, `SELECT json_build_object(`, FILE_FIELDS, `)::text, u."id", u."role"::text, f."name", f."id" `, \
    `FROM "File" f LEFT JOIN "User" u ON u."id" = f."userId" WHERE f."id" = $1 OR f."name" = $1 `, \
    `ORDER BY (f."id" = $1) DESC LIMIT 1`
SQL sql_owned, `SELECT f."name", u."id", u."role"::text, `, \
    `COALESCE(f."maxViews" > 0 AND f."views" >= f."maxViews", false)::text `, \
    `FROM "File" f LEFT JOIN "User" u ON u."id" = f."userId" WHERE f."id" = $1 OR f."name" = $1 `, \
    `ORDER BY (f."id" = $1) DESC LIMIT 1`
SQL sql_update, `UPDATE "File" SET "favorite" = COALESCE($2::boolean, "favorite"), `, \
    `"originalName" = COALESCE($3, "originalName"), "type" = COALESCE($4, "type"), `, \
    `"anonymous" = COALESCE($5::boolean, "anonymous"), `, \
    `"maxViews" = CASE WHEN $6::boolean THEN $7::integer ELSE "maxViews" END, `, \
    `"password" = CASE WHEN $8::boolean THEN $9 ELSE "password" END, `, \
    `"name" = COALESCE($10, "name"), "updatedAt" = now() WHERE "id" = $1`
SQL sql_taken, `SELECT 1 WHERE EXISTS (SELECT 1 FROM "File" WHERE "id" <> $5 AND ("name" = $1 `, \
    `OR ($3::boolean AND position('.' in $1) = 0 AND split_part("name", '.', 1) = $1))) `, \
    `OR ($4::boolean AND EXISTS (SELECT 1 FROM "Url" WHERE "code" IN ($1, $2) OR "vanity" IN ($1, $2)))`
SQL sql_delete, `DELETE FROM "File" WHERE "id" = $1`
SQL sql_begin, `BEGIN`
SQL sql_commit, `COMMIT`
SQL sql_rollback, `ROLLBACK`
SQL sql_lock, `LOCK TABLE "File" IN SHARE ROW EXCLUSIVE MODE`

; $1 is the JSON array of ids as the request sent it
SQL sql_targets, `SELECT f."id", f."name", u."id", u."role"::text FROM "File" f `, \
    `LEFT JOIN "User" u ON u."id" = f."userId" WHERE f."id" IN (SELECT jsonb_array_elements_text($1::jsonb))`
SQL sql_bulk_favorite, `UPDATE "File" SET "favorite" = $2::boolean, "updatedAt" = now() `, \
    `WHERE "id" IN (SELECT jsonb_array_elements_text($1::jsonb))`
SQL sql_bulk_delete, `DELETE FROM "File" WHERE "id" IN (SELECT jsonb_array_elements_text($1::jsonb))`

SQL sql_stats, `SELECT json_build_object(`, \
    `'filesUploaded', f.n, 'favoriteFiles', f.favorites, 'views', f.views, 'avgViews', f.avg_views, `, \
    `'storageUsed', f.storage, 'avgStorageUsed', f.avg_storage, `, \
    `'urlsCreated', u.n, 'urlViews', u.views, `, \
    `'sortTypeCount', COALESCE((SELECT json_object_agg("type", c) FROM `, \
    `(SELECT "type", count(*) AS c FROM "File" WHERE "userId" = $1 GROUP BY "type") types), '{}'::json))::text `, \
    `FROM (SELECT count(*) AS n, count(*) FILTER (WHERE "favorite") AS favorites, `, \
    `COALESCE(sum("views"), 0) AS views, COALESCE(avg("views"), 0)::float8 AS avg_views, `, \
    `COALESCE(sum("size"), 0) AS storage, COALESCE(avg("size"), 0)::float8 AS avg_storage `, \
    `FROM "File" WHERE "userId" = $1) f, `, \
    `(SELECT count(*) AS n, COALESCE(sum("views"), 0) AS views FROM "Url" WHERE "userId" = $1) u`

; What the list query was asked for.
struc LQ
    .page     resq 1
    .perpage  resq 1
    .filter   resq 2
    .favorite resq 1
    .sort     resq 2          ; a sort_columns entry
    .order    resq 2
    .field    resq 2          ; a search_columns entry
    .query    resq 2          ; pointer 0: no search
    .pattern  resq 2          ; %query%, escaped
    .target   resq 2          ; whose files
    .folder   resq 2          ; pointer 0: any
    .tags     resq 2          ; a JSON array, pointer 0: no tag search
    .filerq   resq 2          ; a file request, pointer 0: any
    .bytags   resq 1
endstruc

section .bss align=8
global files_for_page
files_for_page: resq 1     ; the dashboard wants "password" in searches too
digit:    resb 8
lq:       resb LQ_size
number:   resb 32
number2:  resb 32

section .text

; note(msg, len, name, name_len)
note:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov r14, rcx
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, rbx
    mov rsi, r12
    call log_msg
    lea rdi, [k_user]
    mov esi, k_user_len
    mov rdx, [user + USER.name]
    mov rcx, [user + USER.name_len]
    call log_kv
    lea rdi, [k_name]
    mov esi, k_name_len
    mov rdx, r13
    mov rcx, r14
    call log_kv
    call log_end
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; cell(row, index) -> rax = pointer, rdx = length
%macro CELL 2
    mov rax, [%1 + ROW_CELLS + (%2) * CELL_SIZE]
    mov rdx, [%1 + ROW_CELLS + (%2) * CELL_SIZE + 8]
%endmacro

; in_list(ptr, len, table, table_end) -> rax = the matching entry | 0
in_list:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov r13, rdi
    mov r14, rsi
    mov rbx, rdx
    mov r12, rcx
.next:
    cmp rbx, r12
    jae .no
    mov rdi, r13
    mov rsi, r14
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call mem_eq
    test eax, eax
    jnz .yes
    add rbx, 16
    jmp .next
.yes:
    mov rax, rbx
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; GET the query parameter -> rax, rdx; jumps to %2 when it is absent
%macro PARAM 2
    lea rdi, [%1]
    mov esi, %1_len
    call query_get
    test rax, rax
    jz %2
%endmacro

; IS literal: ZF clear when (r12, r13) equals it
%macro IS 1
    mov rdi, r12
    mov rsi, r13
    lea rdx, [%1]
    mov ecx, %1_len
    call mem_eq
    test eax, eax
%endmacro

; list_query() -> 1 with `lq` filled | 0 with the error replied
list_query:
    push rbx
    push r12
    push r13
    push r14
    push r15
    lea rdi, [lq]
    mov ecx, LQ_size / 8
    xor eax, eax
    rep stosq
    mov qword [lq + LQ.perpage], 15
    lea rax, [v_none]
    mov [lq + LQ.filter], rax
    mov qword [lq + LQ.filter + 8], v_none_len
    mov rax, [sort_columns]
    mov [lq + LQ.sort], rax
    mov rax, [sort_columns + 8]
    mov [lq + LQ.sort + 8], rax
    lea rax, [v_desc]
    mov [lq + LQ.order], rax
    mov qword [lq + LQ.order + 8], v_desc_len
    mov rax, [search_columns]
    mov [lq + LQ.field], rax
    mov rax, [search_columns + 8]
    mov [lq + LQ.field + 8], rax

    PARAM q_page, .bad
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    cmp rax, 1
    jl .bad
    cmp rax, MAX_INT32
    jg .bad
    mov [lq + LQ.page], rax

    PARAM q_perpage, .filter
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    cmp rax, 1
    jl .bad
    cmp rax, 100
    jg .bad
    mov [lq + LQ.perpage], rax
.filter:
    PARAM q_filter, .favorite
    mov r12, rax
    mov r13, rdx
    IS v_none
    jnz .filter_ok
    IS v_dashboard
    jnz .filter_ok
    IS v_all
    jz .bad
.filter_ok:
    mov [lq + LQ.filter], r12
    mov [lq + LQ.filter + 8], r13
.favorite:
    PARAM q_favorite, .sort
    mov r12, rax
    mov r13, rdx
    IS v_false
    jnz .sort
    IS v_true
    jz .bad
    mov qword [lq + LQ.favorite], 1
.sort:
    PARAM q_sort, .order
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [sort_columns]
    lea rcx, [sort_columns_end]
    call in_list
    test rax, rax
    jz .bad
    mov rcx, [rax]
    mov [lq + LQ.sort], rcx
    mov rcx, [rax + 8]
    mov [lq + LQ.sort + 8], rcx
.order:
    PARAM q_order, .field
    mov r12, rax
    mov r13, rdx
    IS v_desc
    jnz .field
    IS v_asc
    jz .bad
    mov [lq + LQ.order], r12
    mov [lq + LQ.order + 8], r13
.field:
    PARAM q_field, .query
    mov r12, rax
    mov r13, rdx
    IS v_tags
    jz .column
    mov qword [lq + LQ.bytags], 1
    lea rax, [v_tags]
    mov [lq + LQ.field], rax
    mov qword [lq + LQ.field + 8], v_tags_len
    jmp .query
.column:
    mov rdi, r12
    mov rsi, r13
    lea rdx, [search_columns]
    lea rcx, [search_columns_end]
    call in_list
    test rax, rax
    jz .bad
    mov rcx, [rax]
    mov [lq + LQ.field], rcx
    mov rcx, [rax + 8]
    mov [lq + LQ.field + 8], rcx
.query:
    PARAM q_query, .others
    test rdx, rdx
    jz .others
    mov [lq + LQ.query], rax
    mov [lq + LQ.query + 8], rdx
    mov r12, rax
    mov r13, rdx
    cmp qword [lq + LQ.bytags], 0
    jne .others
    lea rdi, [rdx + rdx + 8]
    call ralloc
    mov rbx, rax
    mov byte [rax], '%'
    mov edx, 1
    xor ecx, ecx
.escape:
    cmp rcx, r13
    jae .escaped
    mov sil, [r12 + rcx]
    inc rcx
    cmp sil, '\'
    je .slash
    cmp sil, '%'
    je .slash
    cmp sil, '_'
    jne .plain
.slash:
    mov byte [rbx + rdx], '\'
    inc rdx
.plain:
    mov [rbx + rdx], sil
    inc rdx
    jmp .escape
.escaped:
    mov byte [rbx + rdx], '%'
    inc rdx
    mov [lq + LQ.pattern], rbx
    mov [lq + LQ.pattern + 8], rdx
.others:
    ; whose files
    mov rax, [user + USER.id]
    mov [lq + LQ.target], rax
    mov rax, [user + USER.id_len]
    mov [lq + LQ.target + 8], rax
    PARAM q_id, .folder
    mov r12, rax
    mov r13, rdx
    DBP 0, r12, r13
    DBP 1, [user + USER.id], [user + USER.id_len]
    call role_param
    DBCALL db_exec, sql_may_list, 3
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    je .later
    mov [lq + LQ.target], r12
    mov [lq + LQ.target + 8], r13
.folder:
    PARAM q_folder, .request
    test rdx, rdx
    jz .request
    mov [lq + LQ.folder], rax
    mov [lq + LQ.folder + 8], rdx
    DBP 0, [lq + LQ.folder], [lq + LQ.folder + 8]
    DBP 1, [user + USER.id], [user + USER.id_len]
    call role_param
    DBCALL db_exec, sql_may_folder, 3
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    je .later
.request:
    PARAM q_request, .wanted
    test rdx, rdx
    jz .wanted
    cmp qword [st_features_file_requests], 0
    je .requests_off
    mov [lq + LQ.filerq], rax
    mov [lq + LQ.filerq + 8], rdx
    DBP 0, [lq + LQ.filerq], [lq + LQ.filerq + 8]
    DBP 1, [lq + LQ.target], [lq + LQ.target + 8]
    DBCALL db_exec, sql_own_request, 2
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    je .no_request
.wanted:
    cmp qword [lq + LQ.bytags], 0
    je .ok
    cmp qword [lq + LQ.query], 0
    je .ok
    DBP 0, [lq + LQ.query], [lq + LQ.query + 8]
    DBP 1, [lq + LQ.target], [lq + LQ.target + 8]
    DBCALL db_exec, sql_wanted_tags, 2
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .internal
    mov rax, [rbx + ROW_CELLS]
    mov [lq + LQ.tags], rax
    mov rax, [rbx + ROW_CELLS + 8]
    mov [lq + LQ.tags + 8], rax
    mov rax, [rbx + ROW_CELLS + CELL_SIZE]
    cmp byte [rax], '0'
    je .nothing                     ; only commas: an empty page
    mov rdi, rax
    mov rsi, [rbx + ROW_CELLS + CELL_SIZE + 8]
    mov rdx, [rbx + ROW_CELLS + 2 * CELL_SIZE]
    mov rcx, [rbx + ROW_CELLS + 2 * CELL_SIZE + 8]
    call mem_eq
    test eax, eax
    jnz .ok
    mov edi, 1032
    call api_error
    jmp .failed
.nothing:
    mov edi, 200
    STRING rsi, edx, `{"page":[],"search":{"field":"tags","query":[]}}`
    call reply_json
    jmp .failed
.internal:
    call api_internal
    jmp .failed
.later:
    mov edi, 9002
    call api_error
    jmp .failed
.requests_off:
    mov edi, 3020
    call api_error
    jmp .failed
.no_request:
    mov edi, 4012
    call api_error
    jmp .failed
.ok:
    mov eax, 1
    jmp .out
.bad:
    mov edi, 1000
    call api_error
.failed:
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; role_param(): parameter 2 is the caller's role, as a digit
role_param:
    mov rax, [user + USER.role]
    add al, '0'
    mov [digit], al
    lea rax, [digit]
    mov [db_params + 2 * 16], rax
    mov qword [db_params + 2 * 16 + 8], 1
    ret

; list_where(sb): append the condition; fill parameters $1..$4
list_where:
    push rbx
    mov rbx, rdi
    lea rsi, [sql_where]
    mov edx, sql_where_len
    call sb_put
    ; the search, on a column from the list above
    cmp qword [lq + LQ.pattern], 0
    je .no_search
    mov rdi, rbx
    SBL ` AND f."`
    SBM [lq + LQ.field], [lq + LQ.field + 8]
    SBL `" ILIKE $4`
    jmp .params
.no_search:
    mov rdi, rbx
    SBL ` AND $4::text IS NULL`
.params:
    DBP 0, [lq + LQ.target], [lq + LQ.target + 8]
    DBP 1, [lq + LQ.filter], [lq + LQ.filter + 8]
    DBPS 2, "f"
    cmp qword [lq + LQ.favorite], 0
    je .pattern
    mov rdi, [lq + LQ.filter]
    mov rsi, [lq + LQ.filter + 8]
    lea rdx, [v_all]
    mov ecx, v_all_len
    call mem_eq
    test eax, eax
    jnz .pattern
    DBPS 2, "t"
.pattern:
    DBP 3, [lq + LQ.pattern], [lq + LQ.pattern + 8]
    DBP 4, [lq + LQ.folder], [lq + LQ.folder + 8]
    DBP 5, [lq + LQ.tags], [lq + LQ.tags + 8]
    DBP 6, [lq + LQ.filerq], [lq + LQ.filerq + 8]
    pop rbx
    ret

; put_files(sb) with the rows of the last query: the objects, comma separated,
; each with its "url" (column 0 is the object, column 1 the name)
put_files:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, [db_q + PGQ.first]
    xor r13d, r13d
.row:
    test r12, r12
    jz .out
    mov rdi, rbx
    test r13, r13
    jz .first
    SBL ","
.first:
    CELL r12, 0
    test rdx, rdx
    jz .next
    dec rdx                         ; without the closing brace
    mov rsi, rax
    mov rdi, rbx
    call sb_put
    SBL `,"url":"`
    cmp qword [st_files_route + 8], 1
    je .slash
    SBM [st_files_route], [st_files_route + 8]
.slash:
    SBL "/"
    CELL r12, 1
    mov rsi, rax
    mov rdi, rbx
    call pct_encode
    SBL `"}`
    inc r13
.next:
    mov r12, [r12 + ROW_NEXT]
    jmp .row
.out:
    pop r13
    pop r12
    pop rbx
    ret

; rows_size() -> room put_files needs for the rows of the last query
rows_size:
    mov rax, 1024
    mov rcx, [db_q + PGQ.first]
.row:
    test rcx, rcx
    jz .out
    add rax, [rcx + ROW_CELLS + 8]
    mov rdx, [rcx + ROW_CELLS + CELL_SIZE + 8]
    lea rdx, [rdx + rdx * 2]        ; a percent-encoded name
    add rax, rdx
    add rax, [st_files_route + 8]
    add rax, 16
    mov rcx, [rcx + ROW_NEXT]
    jmp .row
.out:
    ret

; GET /api/user/files
FUNC api_files_list
    push rbx
    push r12
    push r13
    push r14
    push r15
    call auth_require
    test eax, eax
    jz .out
    call list_query
    test eax, eax
    jz .out

    mov edi, 8192
    call sb_new
    mov rbx, rax
    mov rdi, rax
    lea rsi, [sql_list_head]
    mov edx, sql_list_head_len
    call sb_put
    cmp qword [files_for_page], 0
    jne .with_password
    cmp qword [lq + LQ.query], 0
    jne .from
.with_password:
    lea rsi, [sql_list_password]
    mov edx, sql_list_password_len
    call sb_put
.from:
    lea rsi, [sql_list_from]
    mov edx, sql_list_from_len
    call sb_put
    call list_where
    mov rdi, rbx
    SBL ` ORDER BY f."`
    SBM [lq + LQ.sort], [lq + LQ.sort + 8]
    SBL `" `
    SBM [lq + LQ.order], [lq + LQ.order + 8]
    SBL `, f."id" `
    SBM [lq + LQ.order], [lq + LQ.order + 8]
    SBL ` LIMIT $8::bigint OFFSET $9::bigint`
    lea rdi, [number]
    mov rsi, [lq + LQ.perpage]
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 7, rcx, rax
    mov rax, [lq + LQ.page]
    dec rax
    imul rax, [lq + LQ.perpage]
    mov rsi, rax
    lea rdi, [number2]
    call fmt_u64
    lea rcx, [number2]
    sub rax, rcx
    DBP 8, rcx, rax
    cmp qword [rbx + SB.overflow], 0
    jne .internal
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    mov edx, 9
    call db_exec
    test rax, rax
    jnz .internal

    call rows_size
    mov r14, rax
    mov rax, [lq + LQ.pattern + 8]
    imul rax, rax, 6
    add rax, [lq + LQ.tags + 8]
    lea rdi, [r14 + rax + 512]
    call sb_new
    mov r12, rax                    ; the reply
    mov rdi, rax
    SBL `{"page":[`
    call put_files
    SBL "]"

    mov edi, 4096
    call sb_new
    mov rbx, rax
    mov rdi, rax
    lea rsi, [sql_count]
    mov edx, sql_count_len
    call sb_put
    call list_where
    mov rdi, [rbx + SB.ptr]
    mov rsi, [rbx + SB.len]
    mov edx, 7
    call db_text
    test rax, rax
    js .internal
    jz .internal
    mov r13, rax                    ; total, as text
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    test rax, rax
    js .internal
    add rax, [lq + LQ.perpage]
    dec rax
    xor edx, edx
    div qword [lq + LQ.perpage]
    mov r15, rax                    ; pages

    mov rdi, r12
    SBL `,"total":`
    SBM r13, r14
    SBL `,"pages":`
    mov rsi, r15
    call sb_put_u64
    cmp qword [lq + LQ.query], 0
    je .close
    SBL `,"search":{"field":"`
    SBM [lq + LQ.field], [lq + LQ.field + 8]
    cmp qword [lq + LQ.tags], 0
    je .by_text
    SBL `","query":`
    SBM [lq + LQ.tags], [lq + LQ.tags + 8]
    SBL `}`
    jmp .close
.by_text:
    SBL `","query":"`
    mov rsi, [lq + LQ.query]
    mov rdx, [lq + LQ.query + 8]
    call json_escape
    SBL `"}`
.close:
    SBL "}"
    cmp qword [r12 + SB.overflow], 0
    jne .internal
    mov edi, 200
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call reply_json_db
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

; GET /api/user/recent
FUNC api_recent
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    mov rbx, 3
    PARAM q_take, .query
    mov rdi, rax
    mov rsi, rdx
    call parse_u64
    cmp rax, 1
    jl .bad
    cmp rax, 100
    jg .bad
    mov rbx, rax
.query:
    mov edi, 8192
    call sb_new
    mov r12, rax
    mov rdi, rax
    lea rsi, [sql_list_head]
    mov edx, sql_list_head_len
    call sb_put
    lea rsi, [sql_list_password]
    mov edx, sql_list_password_len
    call sb_put
    lea rsi, [sql_recent_tail]
    mov edx, sql_recent_tail_len
    call sb_put
    lea rdi, [number]
    mov rsi, rbx
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 1, rcx, rax
    DBP 0, [user + USER.id], [user + USER.id_len]
    mov rdi, [r12 + SB.ptr]
    mov rsi, [r12 + SB.len]
    mov edx, 2
    call db_exec
    test rax, rax
    jnz .internal
    call rows_size
    mov rdi, rax
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL "["
    call put_files
    SBL "]"
    cmp qword [r12 + SB.overflow], 0
    jne .internal
    mov edi, 200
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call reply_json_db
    jmp .out
.bad:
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

; GET /api/user/stats
FUNC api_stats
    push rbx
    call auth_require
    test eax, eax
    jz .out
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_stats, 1
    test rax, rax
    js .internal
    jz .internal
    mov edi, 200
    mov rsi, rax
    call reply_json_db
    jmp .out
.internal:
    call api_internal
.out:
    pop rbx
    ret

; ---------------------------------------------------------------- one file ---

; may_touch(owner_id, len, role, role_len) -> 1 when the signed-in user owns it
; or outranks the owner (canInteract)
may_touch:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdx
    mov r12, rcx
    test rdi, rdi
    jz .rank
    mov rdx, [user + USER.id]
    mov rcx, [user + USER.id_len]
    call mem_eq
    test eax, eax
    jnz .out
.rank:
    cmp qword [user + USER.role], ROLE_USER
    je .no
    test rbx, rbx
    jz .yes                         ; no owner counts as a USER
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [v_superadmin]
    mov ecx, v_superadmin_len
    call mem_eq
    test eax, eax
    jnz .no
    cmp qword [user + USER.role], ROLE_SUPERADMIN
    je .yes
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [v_admin]
    mov ecx, v_admin_len
    call mem_eq
    test eax, eax
    jnz .no
.yes:
    mov eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; load_file(id, len) -> rax = the row of sql_one | 0 with the error replied
load_file:
    push rbx
    push r12
    push r13
    DBP 0, rdi, rsi
    DBCALL db_exec, sql_one, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .missing
    CELL rbx, 3                     ; thumbnails are not files of their own
    cmp rdx, thumbnail_prefix_len
    jb .owner
    mov rdi, rax
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    call mem_eq_nocase
    test eax, eax
    jnz .missing
.owner:
    mov rdi, [rbx + ROW_CELLS + CELL_SIZE]
    mov rsi, [rbx + ROW_CELLS + CELL_SIZE + 8]
    mov rdx, [rbx + ROW_CELLS + 2 * CELL_SIZE]
    mov rcx, [rbx + ROW_CELLS + 2 * CELL_SIZE + 8]
    call may_touch
    test eax, eax
    jz .missing
    mov rax, rbx
    jmp .out
.missing:
    mov edi, 4000
    call api_error
    xor eax, eax
    jmp .out
.internal:
    call api_internal
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user/files/:id
FUNC api_file_get
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    mov rdi, r12
    mov rsi, r13
    call load_file
    test rax, rax
    jz .out
    mov edi, 200
    mov rsi, [rax + ROW_CELLS]
    mov rdx, [rax + ROW_CELLS + 8]
    call reply_json_db
.out:
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user/files/:id/raw: the owner's preview. A password still needs its
; token, and nothing is counted.
FUNC api_file_raw
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    DBP 0, r12, r13
    DBCALL db_exec, sql_owned, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .missing
    mov rdi, [rbx + ROW_CELLS + CELL_SIZE]
    mov rsi, [rbx + ROW_CELLS + CELL_SIZE + 8]
    mov rdx, [rbx + ROW_CELLS + 2 * CELL_SIZE]
    mov rcx, [rbx + ROW_CELLS + 2 * CELL_SIZE + 8]
    call may_touch
    test eax, eax
    jz .missing
    CELL rbx, 3                     ; its view limit is used up
    cmp rdx, v_true_len
    je .missing
    mov qword [serve_owner], 1
    CELL rbx, 0
    mov rdi, rax
    mov rsi, rdx
    call raw_serve
    mov qword [serve_owner], 0
    jmp .out
.missing:
    mov edi, 9002
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; What a PATCH asks for; each pointer is 0 when the member is absent.
struc FP
    .favorite  resq 2
    .original  resq 2
    .type      resq 2
    .anonymous resq 2
    .views_set resq 1
    .views     resq 2         ; pointer 0: unlimited
    .pw_set    resq 1
    .password  resq 2         ; pointer 0: remove
    .name      resq 2
    .tags      resq 2         ; a JSON array
    .columns   resq 1         ; a column changes
    .tx        resq 1         ; a transaction is open
    .id        resq 2
    .old       resq 2         ; the current stored name
    .hash      resb 128
endstruc

; FP_BOOL object, key, slot: absent is fine, anything but a boolean is not
%macro FP_BOOL 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
    test rax, rax
    jz %%done
    cmp qword [rax + JSON.type], J_TRUE
    je %%true
    cmp qword [rax + JSON.type], J_FALSE
    jne .schema
    lea rcx, [v_false]
    mov [rsp + %2], rcx
    mov qword [rsp + %2 + 8], v_false_len
    jmp %%done
%%true:
    lea rcx, [v_true]
    mov [rsp + %2], rcx
    mov qword [rsp + %2 + 8], v_true_len
%%done:
%endmacro

; FP_GET key -> rax = node | 0
%macro FP_GET 1
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
%endmacro

; plain_name(node) -> rax = the trimmed text | 0 when it is not a usable file
; name, rdx = its length
plain_name:
    push rbx
    push r12
    sub rsp, 8
    cmp qword [rdi + JSON.type], J_STRING
    jne .no
    mov rax, rdi
    mov rdi, [rax + JSON.ptr]
    mov rsi, [rax + JSON.len]
    call trim
    test rdx, rdx
    jz .no
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    call sanitize_filename
    test eax, eax
    jz .no
    mov rax, rbx
    mov rdx, r12
    jmp .out
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; enforce_type(ptr, len) -> rax = the type to store | 0 with the error replied
enforce_type:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    call normalize_mime
    test rax, rax
    jnz .normal
    lea rax, [octet_stream]
    mov edx, octet_stream_len
.normal:
    mov rbx, rax
    mov r12, rdx
    mov rdi, rax
    mov rsi, rdx
    call disabled_type
    test eax, eax
    jz .keep
    mov rdi, [st_disabled_default]
    mov rsi, [st_disabled_default + 8]
    call normalize_mime
    test rax, rax
    jz .refused
    mov r13, rax
    mov r14, rdx
    mov rdi, rax
    mov rsi, rdx
    call disabled_type
    test eax, eax
    jnz .refused
    mov rax, r13
    mov rdx, r14
    jmp .out
.keep:
    mov rax, rbx
    mov rdx, r12
    jmp .out
.refused:
    lea rdi, [r12 + 64]
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBL "File type "
    SBM rbx, r12
    SBL " is not allowed"
    mov edi, 1065
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call api_error_msg
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; rename_stored(from, from_len, to, to_len) -> 0 | -errno, never overwriting
rename_stored:
    cmp qword [ds_s3], 0            ; the same arguments and result
    jne ds_rename
    push rbx
    push r12
    push r13
    mov r12, rdx
    mov r13, rcx
    call data_path
    mov rbx, rax
    mov rdi, r12
    mov rsi, r13
    call data_path
    mov r12, rax
    mov edi, AT_FDCWD
    mov rsi, rbx
    mov edx, AT_FDCWD
    mov r10, r12
    xor r8d, r8d
    SYSCALL SYS_linkat
    test rax, rax
    js .out
    mov edi, AT_FDCWD
    mov rsi, rbx
    xor edx, edx
    SYSCALL SYS_unlinkat
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; PATCH /api/user/files/:id
FUNC api_file_patch
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, FP_size
    mov r12, rdi
    mov r13, rsi
    mov rdi, rsp
    mov ecx, FP_size / 8
    xor eax, eax
    rep stosq
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax

    FP_BOOL k_favorite, FP.favorite
    FP_BOOL k_anonymous, FP.anonymous
    FP_GET k_max_views
    test rax, rax
    jz .views_done
    mov qword [rsp + FP.views_set], 1
    cmp qword [rax + JSON.type], J_NULL
    je .views_done
    cmp qword [rax + JSON.type], J_NUMBER
    jne .schema
    mov r14, [rax + JSON.ptr]
    mov r15, [rax + JSON.len]
    mov rdi, r14
    mov rsi, r15
    call parse_u64
    test rax, rax
    js .schema
    cmp rax, MAX_INT32
    jg .schema
    test rax, rax
    jz .views_done                  ; 0 means unlimited
    mov [rsp + FP.views], r14
    mov [rsp + FP.views + 8], r15
.views_done:
    FP_GET k_password
    test rax, rax
    jz .password_done
    mov qword [rsp + FP.pw_set], 1
    cmp qword [rax + JSON.type], J_NULL
    je .password_done
    cmp qword [rax + JSON.type], J_STRING
    jne .schema
    cmp qword [rax + JSON.len], 0
    je .password_done
    mov rcx, [rax + JSON.ptr]
    mov [rsp + FP.password], rcx
    mov rcx, [rax + JSON.len]
    mov [rsp + FP.password + 8], rcx
.password_done:
    FP_GET k_original
    test rax, rax
    jz .original_done
    mov rdi, rax
    call plain_name
    test rax, rax
    jz .schema
    mov [rsp + FP.original], rax
    mov [rsp + FP.original + 8], rdx
.original_done:
    FP_GET k_type
    test rax, rax
    jz .type_done
    cmp qword [rax + JSON.type], J_STRING
    jne .schema
    cmp qword [rax + JSON.len], 0
    je .schema
    mov rcx, [rax + JSON.ptr]
    mov [rsp + FP.type], rcx
    mov rcx, [rax + JSON.len]
    mov [rsp + FP.type + 8], rcx
.type_done:
    FP_GET k_name
    test rax, rax
    jz .name_done
    mov rdi, rax
    call plain_name
    test rax, rax
    jz .schema
    mov [rsp + FP.name], rax
    mov [rsp + FP.name + 8], rdx
    cmp rdx, 255
    ja .schema
    cmp rdx, thumbnail_prefix_len
    jb .name_done
    mov rdi, rax
    mov esi, thumbnail_prefix_len
    lea rdx, [thumbnail_prefix]
    mov ecx, thumbnail_prefix_len
    call mem_eq_nocase
    test eax, eax
    jnz .schema
.name_done:
    FP_GET k_tags
    test rax, rax
    jz .load
    mov rdi, rax
    call string_list
    test rax, rax
    jz .schema
    mov [rsp + FP.tags], rax
    mov [rsp + FP.tags + 8], rdx

.load:
    mov rdi, r12
    mov rsi, r13
    call load_file
    test rax, rax
    jz .out
    mov rbx, rax
    CELL rbx, 4
    mov [rsp + FP.id], rax
    mov [rsp + FP.id + 8], rdx
    CELL rbx, 3
    mov [rsp + FP.old], rax
    mov [rsp + FP.old + 8], rdx

    cmp qword [rsp + FP.type], 0
    je .hash
    mov rdi, [rsp + FP.type]
    mov rsi, [rsp + FP.type + 8]
    call enforce_type
    test rax, rax
    jz .out
    mov [rsp + FP.type], rax
    mov [rsp + FP.type + 8], rdx
.hash:
    cmp qword [rsp + FP.password], 0
    je .same_name
    mov rdi, [rsp + FP.password]
    mov rsi, [rsp + FP.password + 8]
    lea rdx, [rsp + FP.hash]
    call password_hash
    test rax, rax
    js .internal
    mov [rsp + FP.password + 8], rax
    lea rax, [rsp + FP.hash]
    mov [rsp + FP.password], rax
.same_name:
    cmp qword [rsp + FP.tags], 0
    je .compare_name
    DBP 0, [rsp + FP.tags], [rsp + FP.tags + 8]
    DBP 1, [rsp + FP.id], [rsp + FP.id + 8]
    DBP 2, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_bad_tags, 3
    test rax, rax
    jnz .internal
    cmp qword [db_q + PGQ.nrows], 0
    je .compare_name
    mov edi, 1032
    call api_error
    jmp .out
.compare_name:
    cmp qword [rsp + FP.name], 0
    je .anything
    mov rdi, [rsp + FP.name]
    mov rsi, [rsp + FP.name + 8]
    mov rdx, [rsp + FP.old]
    mov rcx, [rsp + FP.old + 8]
    call mem_eq
    test eax, eax
    jz .anything
    mov qword [rsp + FP.name], 0
.anything:
    mov rax, [rsp + FP.favorite]
    or rax, [rsp + FP.original]
    or rax, [rsp + FP.type]
    or rax, [rsp + FP.anonymous]
    or rax, [rsp + FP.views_set]
    or rax, [rsp + FP.pw_set]
    or rax, [rsp + FP.name]
    mov [rsp + FP.columns], rax
    or rax, [rsp + FP.tags]
    jz .reply

    cmp qword [rsp + FP.name], 0
    jne .rename
    cmp qword [rsp + FP.tags], 0
    je .update
    lea rdi, [sql_begin]
    mov esi, sql_begin_len
    call db_script
    test rax, rax
    jnz .internal
    mov qword [rsp + FP.tx], 1
    jmp .update
.rename:
    ; a rename: the name must stay unique while the file moves
    lea rdi, [sql_begin]
    mov esi, sql_begin_len
    call db_script
    test rax, rax
    jnz .internal
    lea rdi, [sql_lock]
    mov esi, sql_lock_len
    call db_script
    test rax, rax
    jnz .undo_internal
    mov r14, [rsp + FP.name + 8]    ; its stem
    cmp qword [st_extensionless], 0
    je .stem
    mov rdi, [rsp + FP.name]
    mov rsi, r14
    call stem_len
    mov r14, rax
.stem:
    DBP 0, [rsp + FP.name], r14
    DBP 1, [rsp + FP.name], [rsp + FP.name + 8]
    DBPS 2, "f"
    cmp qword [st_extensionless], 0
    je .flag_urls
    DBPS 2, "t"
.flag_urls:
    DBPS 3, "f"
    cmp qword [st_files_route + 8], 1
    jne .flags
    cmp qword [st_urls_route + 8], 1
    jne .flags
    DBPS 3, "t"
.flags:
    DBP 4, [rsp + FP.id], [rsp + FP.id + 8]
    DBCALL db_exec, sql_taken, 5
    test rax, rax
    jnz .undo_internal
    cmp qword [db_q + PGQ.nrows], 0
    jne .taken
    mov rdi, [rsp + FP.old]
    mov rsi, [rsp + FP.old + 8]
    mov rdx, [rsp + FP.name]
    mov rcx, [rsp + FP.name + 8]
    call rename_stored
    cmp rax, -EEXIST
    je .taken
    test rax, rax
    js .undo_rename
    mov qword [rsp + FP.tx], 1

.update:
    cmp qword [rsp + FP.columns], 0
    je .retag
    DBP 0, [rsp + FP.id], [rsp + FP.id + 8]
    DBP 1, [rsp + FP.favorite], [rsp + FP.favorite + 8]
    DBP 2, [rsp + FP.original], [rsp + FP.original + 8]
    DBP 3, [rsp + FP.type], [rsp + FP.type + 8]
    DBP 4, [rsp + FP.anonymous], [rsp + FP.anonymous + 8]
    DBPS 5, "f"
    cmp qword [rsp + FP.views_set], 0
    je .views_param
    DBPS 5, "t"
.views_param:
    DBP 6, [rsp + FP.views], [rsp + FP.views + 8]
    DBPS 7, "f"
    cmp qword [rsp + FP.pw_set], 0
    je .pw_param
    DBPS 7, "t"
.pw_param:
    DBP 8, [rsp + FP.password], [rsp + FP.password + 8]
    DBP 9, [rsp + FP.name], [rsp + FP.name + 8]
    DBCALL db_exec, sql_update, 10
    test rax, rax
    jnz .update_failed
.retag:
    cmp qword [rsp + FP.tags], 0
    je .commit
    DBP 0, [rsp + FP.id], [rsp + FP.id + 8]
    DBCALL db_exec, sql_untag, 1
    test rax, rax
    jnz .update_failed
    DBP 0, [rsp + FP.id], [rsp + FP.id + 8]
    DBP 1, [rsp + FP.tags], [rsp + FP.tags + 8]
    DBCALL db_exec, sql_tag, 2
    test rax, rax
    jnz .update_failed
.commit:
    cmp qword [rsp + FP.tx], 0
    je .saved
    lea rdi, [sql_commit]
    mov esi, sql_commit_len
    call db_script
    test rax, rax
    jnz .update_failed
.saved:
    lea rdi, [msg_updated]
    mov esi, msg_updated_len
    mov rdx, [rsp + FP.old]
    mov rcx, [rsp + FP.old + 8]
    call note
.reply:
    mov rdi, [rsp + FP.id]
    mov rsi, [rsp + FP.id + 8]
    call load_file
    test rax, rax
    jz .out
    mov edi, 200
    mov rsi, [rax + ROW_CELLS]
    mov rdx, [rax + ROW_CELLS + 8]
    call reply_json_db
    jmp .out

.update_failed:
    cmp qword [rsp + FP.tx], 0
    je .internal
    cmp qword [rsp + FP.name], 0
    je .undo_internal
    mov rdi, [rsp + FP.name]        ; put the file back
    mov rsi, [rsp + FP.name + 8]
    mov rdx, [rsp + FP.old]
    mov rcx, [rsp + FP.old + 8]
    call rename_stored
    jmp .undo_internal
.undo_rename:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
    mov edi, 6002
    call api_error
    jmp .out
.taken:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
    mov edi, 1014
    call api_error
    jmp .out
.undo_internal:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
.internal:
    call api_internal
    jmp .out
.schema:
    mov edi, 1000
    call api_error
.out:
    add rsp, FP_size
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; unlink_stored(name, len)
global unlink_stored
unlink_stored:
    cmp qword [ds_s3], 0
    jne ds_delete
    sub rsp, 8
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
    add rsp, 8
    ret

; DELETE /api/user/files/:id
FUNC api_file_delete
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    call auth_require
    test eax, eax
    jz .out
    lea rdi, [sql_begin]
    mov esi, sql_begin_len
    call db_script
    test rax, rax
    jnz .internal
    lea rdi, [sql_lock]
    mov esi, sql_lock_len
    call db_script
    test rax, rax
    jnz .undo_internal
    mov rdi, r12
    mov rsi, r13
    call load_file
    test rax, rax
    jz .undo
    mov rbx, rax
    CELL rbx, 4
    DBP 0, rax, rdx
    DBCALL db_exec, sql_delete, 1
    test rax, rax
    jnz .undo_internal
    lea rdi, [sql_commit]
    mov esi, sql_commit_len
    call db_script
    test rax, rax
    jnz .internal
    CELL rbx, 3
    mov r14, rax
    mov r15, rdx
    mov rdi, rax
    mov rsi, rdx
    call unlink_stored
    lea rdi, [msg_deleted]
    mov esi, msg_deleted_len
    mov rdx, r14
    mov rcx, r15
    call note
    mov edi, 200
    mov rsi, [rbx + ROW_CELLS]
    mov rdx, [rbx + ROW_CELLS + 8]
    call reply_json_db
    jmp .out
.undo_internal:
    call api_internal
.undo:
    lea rdi, [sql_rollback]
    mov esi, sql_rollback_len
    call db_script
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

; ------------------------------------------------------------------- bulk ---

; string_list(node) -> rax = the array as JSON text, rdx = length
;                  | 0 when it is not an array of strings
string_list:
    push rbx
    push r12
    push r13
    cmp qword [rdi + JSON.type], J_ARRAY
    jne .no
    mov rbx, rdi
    xor r12d, r12d                  ; room: every byte escaped
    mov rcx, [rdi + JSON.child]
.element:
    test rcx, rcx
    jz .write
    cmp qword [rcx + JSON.type], J_STRING
    jne .no
    mov rax, [rcx + JSON.len]
    imul rax, rax, 6
    lea r12, [r12 + rax + 8]
    mov rcx, [rcx + JSON.next]
    jmp .element
.write:
    lea rdi, [r12 + 16]
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    call json_write
    cmp qword [r13 + SB.overflow], 0
    jne .no
    mov rax, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    jmp .out
.no:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; id_list(object) -> rax = the "files" array as JSON text, rdx = length
;                  | 0 with the error replied
id_list:
    push rbx
    push r12
    push r13
    lea rsi, [k_files]
    mov edx, k_files_len
    call json_get
    test rax, rax
    jz .schema
    cmp qword [rax + JSON.type], J_ARRAY
    jne .schema
    cmp qword [rax + JSON.len], 0
    je .schema
    mov rbx, rax
    xor r12d, r12d                  ; room: every byte escaped
    mov rcx, [rax + JSON.child]
.element:
    test rcx, rcx
    jz .write
    cmp qword [rcx + JSON.type], J_STRING
    jne .schema
    mov rax, [rcx + JSON.len]
    imul rax, rax, 6
    lea r12, [r12 + rax + 8]
    mov rcx, [rcx + JSON.next]
    jmp .element
.write:
    lea rdi, [r12 + 16]
    call sb_new
    mov r13, rax
    mov rdi, rax
    mov rsi, rbx
    call json_write
    cmp qword [r13 + SB.overflow], 0
    jne .schema
    mov rax, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    jmp .out
.schema:
    mov edi, 1000
    call api_error
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; check_targets(code) -> 1 when every listed file may be touched | 0 with the
; error replied, naming the positions that may not. $1 is already set.
check_targets:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r14, rdi
    DBCALL db_exec, sql_targets, 1
    test rax, rax
    jnz .internal
    mov edi, 8192
    call sb_new
    mov r13, rax
    mov rdi, rax
    SBL "You don't have the permission to "
    cmp r14, 3013
    jne .modify
    SBL "delete"
    jmp .files
.modify:
    SBL "modify"
.files:
    SBL " files["
    mov r12, [db_q + PGQ.first]
    xor ebx, ebx                    ; position
    xor r15d, r15d                  ; refused
.row:
    test r12, r12
    jz .done
    mov rdi, [r12 + ROW_CELLS + 2 * CELL_SIZE]
    mov rsi, [r12 + ROW_CELLS + 2 * CELL_SIZE + 8]
    mov rdx, [r12 + ROW_CELLS + 3 * CELL_SIZE]
    mov rcx, [r12 + ROW_CELLS + 3 * CELL_SIZE + 8]
    call may_touch
    test eax, eax
    jnz .next
    mov rdi, r13
    test r15, r15
    jz .number
    SBL ", "
.number:
    mov rsi, rbx
    call sb_put_u64
    inc r15
.next:
    inc rbx
    mov r12, [r12 + ROW_NEXT]
    jmp .row
.done:
    mov eax, 1
    test r15, r15
    jz .out
    mov rdi, r13
    SBL "]"
    mov rdi, r14
    mov rsi, [r13 + SB.ptr]
    mov rdx, [r13 + SB.len]
    call api_error_msg
    xor eax, eax
    jmp .out
.internal:
    call api_internal
    xor eax, eax
.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; reply_count(count)
reply_count:
    push rbx
    mov rbx, rdi
    mov edi, 64
    call sb_new
    push rax
    push rax
    mov rdi, rax
    SBL `{"count":`
    mov rsi, rbx
    call sb_put_u64
    SBL "}"
    pop rax
    pop rax
    mov edi, 200
    mov rsi, [rax + SB.ptr]
    mov rdx, [rax + SB.len]
    call reply_json
    pop rbx
    ret

; PATCH /api/user/files/transaction
FUNC api_files_bulk_patch
    push rbx
    push r12
    push r13
    push r14
    push r15
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    mov rdi, rax
    call id_list
    test rax, rax
    jz .out
    DBP 0, rax, rdx
    mov r12, rax
    mov r13, rdx
    RATE 6, 2, 1, 1, .out
    FP_GET k_folder
    test rax, rax
    jz .typed
    cmp qword [rax + JSON.type], J_STRING
    jne .schema
.typed:
    FP_GET k_favorite
    test rax, rax
    jz .folder
    cmp qword [rax + JSON.type], J_TRUE
    je .true
    cmp qword [rax + JSON.type], J_FALSE
    jne .schema
    DBPS 1, "f"
    jmp .favorite
.true:
    DBPS 1, "t"
.favorite:
    mov edi, 3014
    call check_targets
    test eax, eax
    jz .out
    DBCALL db_exec, sql_bulk_favorite, 2
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.affected]
    test r12, r12
    jz .none
    mov rdi, r12
    call reply_count
    jmp .out
.folder:
    FP_GET k_folder
    test rax, rax
    jz .no_action
    cmp qword [rax + JSON.len], 0
    je .no_action
    mov rbx, rax
    DBP 0, [rbx + JSON.ptr], [rbx + JSON.len]
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_own_folder, 2
    test rax, rax
    jnz .internal
    mov rax, [db_q + PGQ.first]
    test rax, rax
    jz .no_folder
    mov r14, [rax + ROW_CELLS]      ; its name
    mov r15, [rax + ROW_CELLS + 8]
    DBP 0, r12, r13
    DBP 1, [rbx + JSON.ptr], [rbx + JSON.len]
    DBP 2, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_bulk_move, 3
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.affected]
    test rbx, rbx
    jz .none_moved
    imul rdi, r15, 6
    add rdi, 64
    call sb_new
    mov r12, rax
    mov rdi, rax
    SBL `{"count":`
    mov rsi, rbx
    call sb_put_u64
    SBL `,"name":"`
    mov rsi, r14
    mov rdx, r15
    call json_escape
    SBL `"}`
    mov edi, 200
    mov rsi, [r12 + SB.ptr]
    mov rdx, [r12 + SB.len]
    call reply_json
    jmp .out
.no_folder:
    mov edi, 4001
    jmp .error
.none_moved:
    mov edi, 4006
    jmp .error
.no_action:
    mov edi, 1020
    jmp .error
.none:
    mov edi, 1028
    jmp .error
.schema:
    mov edi, 1000
.error:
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

; DELETE /api/user/files/transaction
FUNC api_files_bulk_delete
    push rbx
    push r12
    push r13
    push r14
    push r15
    call auth_require
    test eax, eax
    jz .out
    call read_json
    test rax, rax
    jz .out
    mov rbx, rax
    mov rdi, rax
    call id_list
    test rax, rax
    jz .out
    mov r14, rax
    mov r15, rdx
    RATE 7, 2, 1, 1, .out
    xor r12d, r12d                  ; also from storage
    FP_GET k_disk
    test rax, rax
    jz .check
    cmp qword [rax + JSON.type], J_TRUE
    je .disk
    cmp qword [rax + JSON.type], J_FALSE
    jne .schema
    jmp .check
.disk:
    mov r12d, 1
.check:
    DBP 0, r14, r15
    mov edi, 3013
    call check_targets
    test eax, eax
    jz .out
    ; the names, before the rows are gone (they stay in the request's memory)
    mov r13, [db_q + PGQ.first]
    DBP 0, r14, r15
    DBCALL db_exec, sql_bulk_delete, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.affected]
    test rbx, rbx
    jz .none
    test r12d, r12d
    jz .reply
.unlink:
    test r13, r13
    jz .reply
    mov rdi, [r13 + ROW_CELLS + CELL_SIZE]
    mov rsi, [r13 + ROW_CELLS + CELL_SIZE + 8]
    call unlink_stored
    mov r13, [r13 + ROW_NEXT]
    jmp .unlink
.reply:
    lea rdi, [number]
    mov rsi, rbx
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    mov rdx, rcx
    mov rcx, rax
    lea rdi, [msg_bulk_deleted]
    mov esi, msg_bulk_deleted_len
    call note
    mov rdi, rbx
    call reply_count
    jmp .out
.none:
    mov edi, 1027
    jmp .error
.schema:
    mov edi, 1000
.error:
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
