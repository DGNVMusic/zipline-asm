; ZIP downloads of a folder and of everything a user has
; (src/server/routes/api/user/export.ts and folders/[id]/export.ts).
;
; Upstream builds a user's archive in the background. Here it is written before
; the request that asks for it is answered, which holds that worker so long.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "http.inc"
%include "app.inc"

extern auth_require, user, reply_json, api_error, api_error_msg, api_internal
extern query_get, storable, sb_new, sb_put, sb_put_u64, sb_putc, ralloc, mem_eq, mem_copy
extern db_exec, db_text, db_q, db_params, stored_path, make_cuid, fmt_u64, time_now_ms
extern zip_new, zip_add, zip_reply, zip_save, export_disposition
extern response, st_temp_dir

%define CELL(n) (ROW_CELLS + (n) * CELL_SIZE)

section .rodata
LSTR q_id, "id"
LSTR type_zip, "application/zip"
LSTR export_prefix, "zexport_"
LSTR m_missing, "Failed to export "
LSTR body_running, '{"running":true}'
LSTR body_deleted, '{"deleted":true}'

SQL sql_folder, `SELECT "userId", "name" FROM "Folder" WHERE "id" = $1`
; every file below the folder, with the path it gets in the archive. A folder
; name cannot add a level or climb out of the archive.
SQL sql_tree, `WITH RECURSIVE t AS (`, \
    `SELECT "id", ''::text AS path, ARRAY["id"] AS seen FROM "Folder" WHERE "id" = $1 AND "userId" = $2 `, \
    `UNION ALL SELECT f."id", t.path || CASE WHEN f."name" IN ('', '.', '..') THEN '_' `, \
    `ELSE translate(f."name", '/\\', '__') END || '/', t.seen || f."id" `, \
    `FROM "Folder" f JOIN t ON f."parentId" = t."id" WHERE f."userId" = $2 AND NOT f."id" = ANY(t.seen)) `, \
    `SELECT f."name", t.path || f."name" FROM t JOIN "File" f ON f."folderId" = t."id" `, \
    `WHERE left(f."name", 10) <> '.thumbnail' ORDER BY 2`
SQL sql_mine, `SELECT "name" FROM "File" f WHERE "userId" = $1 AND left("name", 10) <> '.thumbnail' `, \
    `AND NOT EXISTS (SELECT 1 FROM "IncompleteFile" i WHERE i."userId" = $1 AND i."status" <> 'COMPLETE' `, \
    `AND i."metadata"->'file'->>'id' = f."id") ORDER BY "createdAt", "id"`
SQL sql_insert, `INSERT INTO "Export" ("id", "updatedAt", "userId", "path", "files", "size") `, \
    `VALUES ($1, now(), $2, $3, $4::int, '0')`
SQL sql_done, `UPDATE "Export" SET "completed" = true, "size" = $2, "updatedAt" = now() WHERE "id" = $1`
SQL sql_drop, `DELETE FROM "Export" WHERE "id" = $1`
SQL sql_one, `SELECT CASE WHEN "completed" THEN 't' ELSE 'f' END, "path" FROM "Export" `, \
    `WHERE "id" = $1 AND "userId" = $2`
SQL sql_list, `SELECT COALESCE(jsonb_agg(jsonb_build_object('id', e."id", `, \
    `'createdAt', `, TS_OPEN, `e."createdAt"`, TS_CLOSE, `, `, \
    `'updatedAt', `, TS_OPEN, `e."updatedAt"`, TS_CLOSE, `, `, \
    `'completed', e."completed", 'files', e."files", 'size', e."size", 'path', e."path") `, \
    `ORDER BY e."createdAt", e."id"), '[]')::text FROM "Export" e WHERE e."userId" = $1`

section .bss align=8
temp:    resb 4608
number:  resb 32

section .text

; temp_file(name, len) -> rax = its C path in the temporary directory | 0 for a
; name that would leave it
temp_file:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    xor eax, eax
    test r12, r12
    jz .out
    cmp r12, 255
    ja .out
    cmp qword [st_temp_dir + 8], 4096
    ja .out
    xor ecx, ecx
.byte:
    cmp byte [rbx + rcx], '/'
    je .out
    cmp byte [rbx + rcx], 0
    je .out
    inc rcx
    cmp rcx, r12
    jb .byte
    lea rdi, [temp]
    mov rsi, [st_temp_dir]
    mov rdx, [st_temp_dir + 8]
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov byte [rax], 0
    lea rax, [temp]
.out:
    pop r13
    pop r12
    pop rbx
    ret

; add_row(zip, stored name, len, entry name, len) -> 1 | 0 when the file is gone
add_row:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rcx
    mov r13, r8
    mov rdi, rsi
    mov rsi, rdx
    call stored_path
    mov rdi, rbx
    mov rsi, rax
    mov rdx, r12
    mov rcx, r13
    call zip_add
    pop r13
    pop r12
    pop rbx
    ret

; GET /api/user/folders/:id/export
FUNC api_folder_export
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
    mov rdi, r12
    mov rsi, r13
    call storable
    test eax, eax
    jz .unknown
    DBP 0, r12, r13
    DBCALL db_exec, sql_folder, 1
    test rax, rax
    jnz .internal
    mov rbx, [db_q + PGQ.first]
    test rbx, rbx
    jz .unknown
    mov rdi, [rbx + CELL(0)]
    mov rsi, [rbx + CELL(0) + 8]
    mov rdx, [user + USER.id]
    mov rcx, [user + USER.id_len]
    call mem_eq
    test eax, eax
    jz .not_yours
    ; the name outlives the next query
    mov r15, [rbx + CELL(1) + 8]
    lea rdi, [r15 + 8]
    call ralloc
    mov r14, rax
    mov rdi, rax
    mov rsi, [rbx + CELL(1)]
    mov rdx, r15
    call mem_copy

    DBP 0, r12, r13
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_tree, 2
    test rax, rax
    jnz .internal
    mov rdi, [db_q + PGQ.nrows]
    call zip_new
    mov r12, rax
    mov rbx, [db_q + PGQ.first]
.file:
    test rbx, rbx
    jz .done
    mov rdi, r12
    mov rsi, [rbx + CELL(0)]
    mov rdx, [rbx + CELL(0) + 8]
    mov rcx, [rbx + CELL(1)]
    mov r8, [rbx + CELL(1) + 8]
    call add_row                    ; one that is gone is left out
    mov rbx, [rbx + ROW_NEXT]
    jmp .file
.done:
    mov rdi, r14
    mov rsi, r15
    call export_disposition
    mov rdi, r12
    call zip_reply
    jmp .out
.unknown:
    mov edi, 4001
    call api_error
    jmp .out
.not_yours:
    mov edi, 3011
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

; wanted_id() -> rax = the ?id= of the request | 0, rdx
wanted_id:
    sub rsp, 8
    lea rdi, [q_id]
    mov esi, q_id_len
    call query_get
    test rax, rax
    jz .out
    test rdx, rdx
    jnz .out
    xor eax, eax
.out:
    add rsp, 8
    ret

; find_export(id, len) -> rax = its row | 0 with the error replied
find_export:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    call storable
    test eax, eax
    jz .unknown
    DBP 0, rbx, r12
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_one, 2
    test rax, rax
    jnz .internal
    mov rax, [db_q + PGQ.first]
    test rax, rax
    jnz .out
.unknown:
    mov edi, 9002
    call api_error
    xor eax, eax
    jmp .out
.internal:
    call api_internal
    xor eax, eax
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; GET /api/user/export: the list, or with ?id= one archive
FUNC api_export_list
    push rbx
    push r12
    sub rsp, 152                    ; struct stat
    call auth_require
    test eax, eax
    jz .out
    call wanted_id
    test rax, rax
    jz .list
    mov rdi, rax
    mov rsi, rdx
    call find_export
    test rax, rax
    jz .out
    mov rbx, rax
    mov rax, [rbx + CELL(0)]
    cmp byte [rax], 't'
    jne .unfinished
    mov rdi, [rbx + CELL(1)]
    mov rsi, [rbx + CELL(1) + 8]
    call temp_file
    test rax, rax
    jz .gone
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_CLOEXEC | O_NOFOLLOW
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .gone
    ; from here the reply owns the descriptor
    mov [response + RES.file_fd], rax
    mov rdi, rax
    mov rsi, rsp
    SYSCALL SYS_fstat
    test rax, rax
    js .internal
    mov rax, [rsp + 48]             ; st_size
    mov [response + RES.file_len], rax
    mov qword [response + RES.file_off], 0
    mov qword [response + RES.status], 200
    lea rax, [type_zip]
    mov [response + RES.ctype_ptr], rax
    mov qword [response + RES.ctype_len], type_zip_len
    jmp .out
.list:
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_text, sql_list, 1
    test rax, rax
    jle .internal
    mov rsi, rax
    mov edi, 200
    call reply_json
    jmp .out
.unfinished:
    mov edi, 1024
    call api_error
    jmp .out
.gone:
    mov edi, 9002
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, 152
    pop r12
    pop rbx
    ret

; DELETE /api/user/export?id=
FUNC api_export_delete
    push rbx
    push r12
    push r13
    call auth_require
    test eax, eax
    jz .out
    call wanted_id
    test rax, rax
    jz .which
    mov r12, rax
    mov r13, rdx
    mov rdi, rax
    mov rsi, rdx
    call find_export
    test rax, rax
    jz .out
    mov rdi, [rax + CELL(1)]
    mov rsi, [rax + CELL(1) + 8]
    call temp_file
    test rax, rax
    jz .forget
    mov rsi, rax
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat            ; already gone is as good
.forget:
    DBP 0, r12, r13
    DBCALL db_exec, sql_drop, 1
    test rax, rax
    jnz .internal
    mov edi, 200
    lea rsi, [body_deleted]
    mov edx, body_deleted_len
    call reply_json
    jmp .out
.which:
    mov edi, 1029
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    pop r13
    pop r12
    pop rbx
    ret

; POST /api/user/export
FUNC api_export_create
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 16                     ; [0] the file, [8] its name
    call auth_require
    test eax, eax
    jz .out
    RATE 14, 5, 1, 1, .out
    DBP 0, [user + USER.id], [user + USER.id_len]
    DBCALL db_exec, sql_mine, 1
    test rax, rax
    jnz .internal
    mov r12, [db_q + PGQ.nrows]
    test r12, r12
    jz .nothing
    mov rdi, r12
    call zip_new
    mov r13, rax                    ; the archive
    mov rbx, [db_q + PGQ.first]
.file:
    test rbx, rbx
    jz .collected
    mov rdi, r13
    mov rsi, [rbx + CELL(0)]
    mov rdx, [rbx + CELL(0) + 8]
    mov rcx, rsi
    mov r8, rdx
    call add_row
    test eax, eax
    jz .missing
    mov rbx, [rbx + ROW_NEXT]
    jmp .file
.collected:
    ; "zexport_<user>_<milliseconds>_<files>.zip"
    mov rdi, [user + USER.id_len]
    add rdi, 96
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "zexport_"
    SBM [user + USER.id], [user + USER.id_len]
    SBL "_"
    call time_now_ms
    mov rsi, rax
    mov rdi, r14
    call sb_put_u64
    SBL "_"
    mov rsi, r12
    call sb_put_u64
    SBL ".zip"

    mov edi, 24
    call ralloc
    mov r15, rax                    ; the row's id
    mov rdi, rax
    call make_cuid
    lea rdi, [number]
    mov rsi, r12
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 3, rcx, rax
    DBP 0, r15, 24
    DBP 1, [user + USER.id], [user + USER.id_len]
    DBP 2, [r14 + SB.ptr], [r14 + SB.len]
    DBCALL db_exec, sql_insert, 4
    test rax, rax
    jnz .internal

    mov rdi, [r14 + SB.ptr]
    mov rsi, [r14 + SB.len]
    call temp_file
    test rax, rax
    jz .failed
    mov rbx, rax
    mov rsi, rax
    mov edi, AT_FDCWD
    mov edx, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js .failed
    mov [rsp], rax
    mov rdi, r13
    mov rsi, rax
    call zip_save
    mov r13, rax
    mov r14, rdx                    ; its size
    mov rdi, [rsp]
    SYSCALL SYS_close
    test r13, r13
    jnz .unwritten
    lea rdi, [number]
    mov rsi, r14
    call fmt_u64
    lea rcx, [number]
    sub rax, rcx
    DBP 1, rcx, rax
    DBP 0, r15, 24
    DBCALL db_exec, sql_done, 2
    test rax, rax
    jnz .internal
    mov edi, 200
    lea rsi, [body_running]
    mov edx, body_running_len
    call reply_json
    jmp .out
.unwritten:
    mov rsi, rbx
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
.failed:
    DBP 0, r15, 24
    DBCALL db_exec, sql_drop, 1
    jmp .internal
.missing:
    mov rdi, [rbx + CELL(0) + 8]
    add rdi, 64
    call sb_new
    mov r14, rax
    mov rdi, rax
    SBL "Failed to export "
    SBM [rbx + CELL(0)], [rbx + CELL(0) + 8]
    mov edi, 9004
    mov rsi, [r14 + SB.ptr]
    mov rdx, [r14 + SB.len]
    call api_error_msg
    jmp .out
.nothing:
    mov edi, 1025
    call api_error
    jmp .out
.internal:
    call api_internal
.out:
    add rsp, 16
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
