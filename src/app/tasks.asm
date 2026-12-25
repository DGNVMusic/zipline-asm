; Background tasks (src/lib/tasks) and the maintenance actions of an
; administrator (src/lib/server-util). The tasks have a process of their own,
; forked by the master next to the workers. Each runs once at start and then
; whenever its interval has passed.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "endpoint.inc"

extern partial_sweep
extern ds_s3, ds_delete, ds_size, ds_list
extern endpoint_run, data_path, ralloc, sb_new, sb_put, sb_put_u64
extern arena_init, arena_reset, db_arena_ready, db_exec, db_q, db_params
extern settings_sync, time_mono_ms, parse_duration, make_cuid, mem_eq
extern req_arena, cfg_db_enabled, task_entry
extern log_begin, log_msg, log_kv_u64, log_end
extern st_temp_dir, st_datasource_dir, st_delete_max_views, st_features_metrics_enabled
extern st_features_thumbnails_enabled
extern st_tasks_delete_interval, st_tasks_clear_invites_interval, st_tasks_max_views_interval
extern st_tasks_metrics_interval, st_tasks_clean_thumbnails_interval
extern st_tasks_thumbnails_interval, thumbnails_task, thumbnails_init, thumbnails_poll, thumbnails_pending
extern keep_rerun, request_thumbnails

%define TASK_ARENA (32 << 20)

section .rodata
LSTR log_name, "tasks"
LSTR msg_files, "deleted files"
LSTR msg_urls, "deleted urls"
LSTR msg_invites, "deleted expired/max used invites"
LSTR msg_thumbnails, "deleted orphaned thumbnails"
LSTR msg_memory, "could not allocate memory"
LSTR k_count, "count"
LSTR thumb_prefix, ".thumbnail."
tick: dq 1, 0

SQL sql_expired, `DELETE FROM "File" WHERE "deletesAt" <= now() RETURNING "name"`
SQL sql_viewed, `DELETE FROM "File" WHERE "maxViews" > 0 AND "views" >= "maxViews" RETURNING "name"`
SQL sql_viewed_urls, `DELETE FROM "Url" WHERE "maxViews" > 0 AND "views" >= "maxViews" RETURNING "id"`
SQL sql_invites, `DELETE FROM "Invite" WHERE "expiresAt" <= now() `, \
    `OR ("maxUses" IS NOT NULL AND "uses" >= "maxUses") RETURNING "id"`
SQL sql_metrics, `INSERT INTO "Metric" ("id", "updatedAt", "data") SELECT $1, now(), json_build_object(`, \
    `'files', (SELECT count(*) FROM "File"), 'urls', (SELECT count(*) FROM "Url"), `, \
    `'users', (SELECT count(*) FROM "User"), `, \
    `'storage', (SELECT COALESCE(sum("size"), 0) FROM "File"), `, \
    `'fileViews', (SELECT COALESCE(sum("views"), 0) FROM "File"), `, \
    `'urlViews', (SELECT COALESCE(sum("views"), 0) FROM "Url"), `, \
    `'filesUsers', COALESCE((SELECT json_agg(x) FROM (SELECT u."username", count(*) AS "sum", `, \
    `COALESCE(sum(f."views"), 0) AS "views", COALESCE(sum(f."size"), 0) AS "storage" FROM "File" f `, \
    `LEFT JOIN "User" u ON u."id" = f."userId" GROUP BY f."userId", u."username") x), '[]'), `, \
    `'urlsUsers', COALESCE((SELECT json_agg(x) FROM (SELECT u."username", count(*) AS "sum", `, \
    `COALESCE(sum(r."views"), 0) AS "views" FROM "Url" r LEFT JOIN "User" u ON u."id" = r."userId" `, \
    `GROUP BY r."userId", u."username") x), '[]'), `, \
    `'types', COALESCE((SELECT json_agg(x) FROM (SELECT "type", count(*) AS "sum" FROM "File" `, \
    `GROUP BY "type") x), '[]'))`
SQL sql_thumbnail, `SELECT 1 FROM "Thumbnail" WHERE "path" = $1 LIMIT 1`
SQL sql_thumbnails, `SELECT "id", "path" FROM "Thumbnail"`
SQL sql_drop_thumbnail, `DELETE FROM "Thumbnail" WHERE "id" = $1`
SQL sql_all_files, `SELECT "id", "name", "size" FROM "File" WHERE $1::boolean OR "size" = 0`
SQL sql_set_size, `UPDATE "File" SET "size" = $2 WHERE "id" = $1`
SQL sql_drop_file, `DELETE FROM "File" WHERE "id" = $1`

; TASK interval setting, routine
%macro TASK 2
    dq %1, %2, 0                    ; .. and when it last ran (0: never)
%endmacro

section .rodata
partial_text: db "30min"
section .data
align 8
partial_interval: dq partial_text, 5
tasks:
    TASK st_tasks_delete_interval, delete_expired
    TASK st_tasks_max_views_interval, delete_viewed
    TASK st_tasks_clear_invites_interval, clear_invites
    TASK st_tasks_clean_thumbnails_interval, clean_thumbnails
    TASK st_tasks_metrics_interval, record_metrics
    TASK st_tasks_thumbnails_interval, thumbnails_task
    TASK partial_interval, partial_sweep
tasks_end:

section .bss align=16
task_arena: resb ARENA_size
statbuf:    resb 144
dirents:    resb 8192

section .text

; tasks_register(): have the master start the task process
FUNC tasks_register
    cmp qword [cfg_db_enabled], 0
    je .out
    call thumbnails_init
    lea rax, [tasks_run]
    mov [task_entry], rax
.out:
    ret

; tasks_run(): never returns
tasks_run:
    sub rsp, 8
    lea rdi, [task_arena]
    mov esi, TASK_ARENA
    call arena_init
    test rax, rax
    js .no_memory
.round:
    lea rbx, [tasks]
.task:
    lea rax, [tasks_end]
    cmp rbx, rax
    jae .sleep
    cmp qword [rbx + 16], 0
    je .due
    mov rax, [rbx]
    mov rdi, [rax]
    mov rsi, [rax + 8]
    call parse_duration
    test rax, rax
    jle .next                       ; 0: only at start
    mov r12, rax
    call time_mono_ms
    sub rax, [rbx + 16]
    cmp rax, r12
    jb .next
.due:
    lea rdi, [task_arena]
    call arena_reset
    lea rax, [task_arena]
    mov [req_arena], rax
    call settings_sync
    call db_arena_ready
    test rax, rax
    js .next
    call time_mono_ms
    mov [rbx + 16], rax
    call [rbx + 8]
.next:
    add rbx, 24
    jmp .task
.sleep:
    ; thumbnails asked for between the intervals
    call thumbnails_pending
    test eax, eax
    jz .rest
    lea rdi, [task_arena]
    call arena_reset
    lea rax, [task_arena]
    mov [req_arena], rax
    call settings_sync
    call db_arena_ready
    test rax, rax
    js .rest
    call thumbnails_poll
.rest:
    lea rdi, [tick]
    xor esi, esi
    SYSCALL SYS_nanosleep
    jmp .round
.no_memory:
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_memory]
    mov esi, msg_memory_len
    call log_msg
    call log_end
    mov edi, 1
    SYSCALL SYS_exit_group

; report(count, msg, len): a line about what a task did, when it did anything
report:
    test rdi, rdi
    jz .out
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    mov rdi, r12
    mov rsi, r13
    call log_msg
    lea rdi, [k_count]
    mov esi, k_count_len
    mov rdx, rbx
    call log_kv_u64
    call log_end
    pop r13
    pop r12
    pop rbx
.out:
    ret

; remove_stored(rows) -> how many: column 0 names stored files to delete
remove_stored:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    xor r12d, r12d
.next:
    test rbx, rbx
    jz .out
    inc r12
    mov rdi, [rbx + ROW_CELLS]
    mov rsi, [rbx + ROW_CELLS + 8]
    test rdi, rdi
    jz .skip
    cmp qword [ds_s3], 0
    je .local
    call ds_delete
    jmp .skip
.local:
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
.skip:
    mov rbx, [rbx + ROW_NEXT]
    jmp .next
.out:
    mov rax, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

delete_expired:
    sub rsp, 8
    DBCALL db_exec, sql_expired, 0
    test rax, rax
    jnz .out
    mov rdi, [db_q + PGQ.first]
    call remove_stored
    mov rdi, rax
    lea rsi, [msg_files]
    mov edx, msg_files_len
    call report
.out:
    add rsp, 8
    ret

delete_viewed:
    sub rsp, 8
    cmp qword [st_delete_max_views], 0
    je .out
    DBCALL db_exec, sql_viewed, 0
    test rax, rax
    jnz .out
    mov rdi, [db_q + PGQ.first]
    call remove_stored
    mov rdi, rax
    lea rsi, [msg_files]
    mov edx, msg_files_len
    call report
    DBCALL db_exec, sql_viewed_urls, 0
    test rax, rax
    jnz .out
    mov rdi, [db_q + PGQ.nrows]
    lea rsi, [msg_urls]
    mov edx, msg_urls_len
    call report
.out:
    add rsp, 8
    ret

clear_invites:
    sub rsp, 8
    DBCALL db_exec, sql_invites, 0
    test rax, rax
    jnz .out
    mov rdi, [db_q + PGQ.nrows]
    lea rsi, [msg_invites]
    mov edx, msg_invites_len
    call report
.out:
    add rsp, 8
    ret

record_metrics:
    sub rsp, 40
    cmp qword [st_features_metrics_enabled], 0
    je .out
    mov rdi, rsp
    call make_cuid
    DBP 0, rsp, 24
    DBCALL db_exec, sql_metrics, 1
.out:
    add rsp, 40
    ret

; stored_size(name, len) -> rax = the file's size, or -errno
stored_size:
    cmp qword [ds_s3], 0
    jne ds_size
    sub rsp, 8
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    lea rdx, [statbuf]
    xor r10d, r10d
    SYSCALL SYS_newfstatat
    test rax, rax
    js .out
    mov rax, [statbuf + 48]
.out:
    add rsp, 8
    ret

; dir_each(path, routine, argument) -> 0 | -errno
; routine(name, len, argument) is called for every entry but "." and "..".
FUNC dir_each
    push rbx
    push r12
    push r13
    push r14
    push r15
    push rbp
    sub rsp, 8
    mov rbp, rdx
    mov r15, rsi
    mov rsi, rdi
    mov edi, AT_FDCWD
    mov edx, O_RDONLY | O_DIRECTORY | O_CLOEXEC
    xor r10d, r10d
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
.batch:
    mov rdi, rbx
    lea rsi, [dirents]
    mov edx, 8192
    SYSCALL SYS_getdents64
    test rax, rax
    jle .close
    mov r14, rax
    xor r13d, r13d
.entry:
    cmp r13, r14
    jae .batch
    lea r12, [dirents]
    add r12, r13
    movzx eax, word [r12 + 16]      ; d_reclen
    add r13, rax
    add r12, 19                     ; d_name
    xor esi, esi
.length:
    cmp byte [r12 + rsi], 0
    je .named
    inc rsi
    jmp .length
.named:
    cmp byte [r12], '.'
    jne .call
    cmp rsi, 1
    je .entry
    cmp rsi, 2
    jne .call
    cmp byte [r12 + 1], '.'
    je .entry
.call:
    mov rdi, r12
    mov rdx, rbp
    call r15
    jmp .entry
.close:
    mov rdi, rbx
    SYSCALL SYS_close
    xor eax, eax
.out:
    add rsp, 8
    pop rbp
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; a thumbnail file that no row names
orphan_file:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx                    ; the count
    cmp rsi, thumb_prefix_len
    jb .out
    mov esi, thumb_prefix_len
    lea rdx, [thumb_prefix]
    mov ecx, thumb_prefix_len
    call mem_eq
    test eax, eax
    jz .out
    DBP 0, rbx, r12
    DBCALL db_exec, sql_thumbnail, 1
    test rax, rax
    jnz .out
    cmp qword [db_q + PGQ.nrows], 0
    jne .out
    mov rdi, rbx
    mov rsi, r12
    cmp qword [ds_s3], 0
    je .local
    call ds_delete
    jmp .counted
.local:
    call data_path
    mov rsi, rax
    mov edi, AT_FDCWD
    xor edx, edx
    SYSCALL SYS_unlinkat
.counted:
    inc qword [r13]
.out:
    pop r13
    pop r12
    pop rbx
    ret

clean_thumbnails:
    push rbx
    push r12
    sub rsp, 24
    mov qword [rsp], 0
    cmp qword [ds_s3], 0
    je .directory
    lea rdi, [thumb_prefix]
    mov esi, thumb_prefix_len
    lea rdx, [orphan_file]
    mov rcx, rsp
    xor r8d, r8d
    call ds_list
    jmp .listed
.directory:
    mov rdi, [st_datasource_dir]
    lea rsi, [orphan_file]
    mov rdx, rsp
    call dir_each
.listed:
    ; rows whose file is gone
    DBCALL db_exec, sql_thumbnails, 0
    test rax, rax
    jnz .out
    mov rbx, [db_q + PGQ.first]
.row:
    test rbx, rbx
    jz .done
    mov rdi, [rbx + ROW_CELLS + 16]
    mov rsi, [rbx + ROW_CELLS + 24]
    call stored_size
    test rax, rax
    jg .next
    cmp qword [ds_s3], 0            ; a bucket that cannot be asked has
    je .gone                        ; not lost the file
    cmp rax, -ENOENT
    je .gone
    test rax, rax
    js .next
.gone:
    DBP 0, [rbx + ROW_CELLS], [rbx + ROW_CELLS + 8]
    DBCALL db_exec, sql_drop_thumbnail, 1
    inc qword [rsp]
.next:
    mov rbx, [rbx + ROW_NEXT]
    jmp .row
.done:
    mov rdi, [rsp]
    lea rsi, [msg_thumbnails]
    mov edx, msg_thumbnails_len
    call report
.out:
    add rsp, 24
    pop r12
    pop rbx
    ret

; ------------------------------------------------------- maintenance routes ---

section .rodata
LSTR no_temp_dir, '{"status":"Temp directory does not exist, so no files were cleared."}'
LSTR no_temp_files, '{"status":"No temporary zipline files found, so no files were cleared."}'
LSTR cleared_open, '{"status":"Cleared '
LSTR cleared_close, ' temporary zipline files."}'
LSTR some_missing, {'{"status":"At least one file did not exist within the datasource but was on the ', \
    'database, re run the script with the force delete option on to remove these files."}'}
LSTR all_done, '{"status":"Finished requerying all files."}'
LSTR k_force_delete, "forceDelete"
LSTR k_force_update, "forceUpdate"

section .bss
force_delete: resq 1
force_update: resq 1
temp_path:    resb 4608

section .text

extern json_get, mem_copy

; remove a file of the temp directory
temp_file:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    cmp r12, 255
    ja .out
    mov rax, [st_temp_dir + 8]
    cmp rax, 4096
    ja .out
    lea rdi, [temp_path]
    mov rsi, [st_temp_dir]
    mov rdx, rax
    call mem_copy
    mov byte [rax], '/'
    lea rdi, [rax + 1]
    mov rsi, rbx
    lea rdx, [r12 + 1]
    call mem_copy
    mov edi, AT_FDCWD
    lea rsi, [temp_path]
    xor edx, edx
    SYSCALL SYS_unlinkat
    test rax, rax
    js .out
    inc qword [r13]
.out:
    pop r13
    pop r12
    pop rbx
    ret

; clear_temp(id, len) -> the reply
clear_temp:
    push rbx
    push r12
    sub rsp, 24
    mov qword [rsp], 0
    mov rdi, [st_temp_dir]
    lea rsi, [temp_file]
    mov rdx, rsp
    call dir_each
    test rax, rax
    js .missing
    cmp qword [rsp], 0
    je .empty
    mov edi, 256
    call sb_new
    mov rbx, rax
    mov rdi, rax
    lea rsi, [cleared_open]
    mov edx, cleared_open_len
    call sb_put
    mov rsi, [rsp]
    call sb_put_u64
    lea rsi, [cleared_close]
    mov edx, cleared_close_len
    call sb_put
    mov rax, [rbx + SB.ptr]
    mov rdx, [rbx + SB.len]
    jmp .out
.missing:
    lea rax, [no_temp_dir]
    mov edx, no_temp_dir_len
    jmp .out
.empty:
    lea rax, [no_temp_files]
    mov edx, no_temp_files_len
.out:
    add rsp, 24
    pop r12
    pop rbx
    ret

; the two switches of a size requery, kept for after the transaction
keep_switches:
    push rbx
    mov rbx, rdi
    mov qword [force_delete], 0
    mov qword [force_update], 0
    test rbx, rbx
    jz .out
%macro SWITCH 2
    mov rdi, rbx
    lea rsi, [%1]
    mov edx, %1_len
    call json_get
    test rax, rax
    jz %%off
    cmp qword [rax + JSON.type], J_TRUE
    sete byte [%2]
%%off:
%endmacro
    SWITCH k_force_delete, force_delete
    SWITCH k_force_update, force_update
.out:
    xor eax, eax
    xor edx, edx
    pop rbx
    ret

; requery_size(id, len) -> the reply
requery_size:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 40
    xor r14d, r14d                  ; whether a file was missing
    DBPS 0, "false"
    cmp qword [force_update], 0
    je .which
    DBPS 0, "true"
.which:
    DBCALL db_exec, sql_all_files, 1
    test rax, rax
    jnz .done
    mov rbx, [db_q + PGQ.first]
.file:
    test rbx, rbx
    jz .done
    mov rdi, [rbx + ROW_CELLS + 16]
    mov rsi, [rbx + ROW_CELLS + 24]
    call stored_size
    test rax, rax
    js .missing
    jz .next
    mov rdi, rsp
    mov rsi, rax
    extern fmt_u64
    call fmt_u64
    sub rax, rsp
    mov r12, rax
    DBP 0, [rbx + ROW_CELLS], [rbx + ROW_CELLS + 8]
    DBP 1, rsp, r12
    DBCALL db_exec, sql_set_size, 2
    jmp .next
.missing:
    cmp qword [force_delete], 0
    je .note
    DBP 0, [rbx + ROW_CELLS], [rbx + ROW_CELLS + 8]
    DBCALL db_exec, sql_drop_file, 1
    jmp .next
.note:
    mov r14d, 1
.next:
    mov rbx, [rbx + ROW_NEXT]
    jmp .file
.done:
    test r14, r14
    jnz .partial
    lea rax, [all_done]
    mov edx, all_done_len
    jmp .out
.partial:
    lea rax, [some_missing]
    mov edx, some_missing_len
.out:
    add rsp, 40
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

ENDPOINT api_clear_temp, A_ADMIN | RL(1), "cleared temp files"
    CALL_AFTER clear_temp
END_ENDPOINT

%define ZEROS `(SELECT "id", "name" FROM "File" WHERE "size" = 0) z`

ENDPOINT api_zeros_list, A_ADMIN
    REPLY `SELECT json_build_object('files', COALESCE(json_agg(json_build_object('id', z."id", `, \
        `'name', z."name")), '[]'::json))::text FROM `, ZEROS, ` WHERE $1::jsonb IS NOT NULL `
END_ENDPOINT

ENDPOINT api_zeros_clear, A_ADMIN | RL(1), "cleared zero-byte files"
    REPLY `SELECT json_build_object('status', 'Cleared ' || count(*) || ' files with a size of 0.')::text `, \
        `FROM `, ZEROS, ` WHERE $1::jsonb IS NOT NULL`
    UNLINK `DELETE FROM "File" WHERE "size" = 0 AND $1::jsonb IS NOT NULL RETURNING "name"`
END_ENDPOINT

ENDPOINT api_requery_size, A_ADMIN | RL(1), "requerying size"
    FIELD "forceDelete", T_BOOL
    FIELD "forceUpdate", T_BOOL
    VERIFY keep_switches
    CALL_AFTER requery_size
END_ENDPOINT

ENDPOINT api_thumbnails, A_ADMIN | RL(1), "thumbnails task manually run"
    FIELD "rerun", T_BOOL
    CHECK `SELECT CASE WHEN `, CFG("thumbnails"), ` = 0 THEN 4011 END WHERE $1::jsonb IS NOT NULL`
    VERIFY keep_rerun
    CALL_AFTER request_thumbnails
END_ENDPOINT
