; Bring the database up to date at startup, the way upstream's runMigrations
; does: create it if missing, take the same advisory lock, adopt a complete
; Prisma history, then apply what drizzle has not recorded, in one transaction.

%include "macros.inc"
%include "structs.inc"
%include "crypto.inc"
%include "db.inc"

extern pg_connect, pg_close, pg_script, pg_query
extern db_conn, db_arena, db_arena_ready, db_log_error
extern migrations, migrations_end, prisma_check, prisma_check_len
extern sha256_desc, hash_oneshot, hex_encode, mem_copy, mem_eq
extern log_begin, log_msg, log_kv, log_kv_u64, log_end

%define MIG_name       0
%define MIG_sql        16
%define MIG_millis     32
%define MIG_size       48
%define LOCK_TIMEOUT   600          ; another instance may be migrating
%define NAME_LIMIT     256          ; database name when it has to be created

section .rodata
LSTR log_name, "migrations"
LSTR m_connect, "could not connect to the database"
LSTR m_create, "could not create the database"
LSTR m_created, "database created"
LSTR m_lock, "could not take the migration lock"
LSTR m_history, "could not read the migration history"
LSTR m_prisma, "cannot safely migrate from prisma to drizzle; repair the database with the previous Zipline release first, nothing was changed"
LSTR m_adopted, "adopted the prisma migration history"
LSTR m_apply, "applying migration"
LSTR m_failed, "migration failed, nothing was applied"
LSTR m_done, "database is up to date"
LSTR k_name, "name"
LSTR k_problem, "problem"
LSTR k_applied, "applied"

LSTR s_maintenance, "postgres"
LSTR s_create, 'CREATE DATABASE "'
LSTR lock_name, "zipline:drizzle-migrations"
LSTR table_name, "drizzle.__drizzle_migrations"
LSTR prisma_name, "public._prisma_migrations"
LSTR q_lock, "SELECT pg_advisory_lock(hashtextextended($1, 0))"
LSTR q_exists, "SELECT to_regclass($1) IS NOT NULL"
LSTR q_history, "SELECT EXISTS (SELECT FROM drizzle.__drizzle_migrations)"
LSTR q_applied, "SELECT 1 FROM drizzle.__drizzle_migrations WHERE name = $1"
LSTR q_insert, "INSERT INTO drizzle.__drizzle_migrations (hash, created_at, name) VALUES ($1, $2, $3)"
LSTR q_adopt, "INSERT INTO drizzle.__drizzle_migrations (hash, created_at, name, applied_at) VALUES ($1, $2, $3, NULL)"
LSTR s_table, "CREATE SCHEMA IF NOT EXISTS drizzle; CREATE TABLE IF NOT EXISTS drizzle.__drizzle_migrations (id serial PRIMARY KEY, hash text NOT NULL, created_at bigint, name text, applied_at timestamp with time zone DEFAULT now())"
LSTR s_columns, "ALTER TABLE drizzle.__drizzle_migrations ADD COLUMN IF NOT EXISTS name text; ALTER TABLE drizzle.__drizzle_migrations ADD COLUMN IF NOT EXISTS applied_at timestamp with time zone DEFAULT now()"
LSTR s_begin, "BEGIN"
LSTR s_begin_snapshot, "BEGIN ISOLATION LEVEL REPEATABLE READ"
LSTR s_commit, "COMMIT"
LSTR s_rollback, "ROLLBACK"
LSTR breakpoint, "--> statement-breakpoint"

%define hexhash_len 64

section .bss align=16
query:   resb PGQ_size
params:  resq 6
cfg:     resb DBCFG_size
digest:  resb 32
hexhash: resb 64
create:  resb 2 * NAME_LIMIT + 32
applied: resq 1

section .text

; say(level, msg, len [, key, key_len, value, value_len])
%macro SAY 2
    mov edi, %1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [%2]
    mov esi, %2_len
    call log_msg
%endmacro

; SCRIPT name -> rax
%macro SCRIPT 1
    lea rsi, [%1]
    mov edx, %1_len
    lea rdi, [db_conn]
    call pg_script
%endmacro

%macro PARAM 3                      ; index, pointer, length
    mov rax, %2
    mov [params + 16 * %1], rax
    mov rax, %3
    mov [params + 16 * %1 + 8], rax
%endmacro

%macro PARAM_L 2                    ; index, literal
    lea rax, [%2]
    mov [params + 16 * %1], rax
    mov qword [params + 16 * %1 + 8], %2_len
%endmacro

; run(sql, len, nparams) -> rax; the result is in query
run:
    mov [query + PGQ.sql], rdi
    mov [query + PGQ.sql_len], rsi
    mov [query + PGQ.nparams], rdx
    lea rax, [params]
    mov [query + PGQ.params], rax
    lea rax, [db_arena]
    mov [query + PGQ.arena], rax
    call db_arena_ready
    test rax, rax
    js .out
    lea rdi, [db_conn]
    lea rsi, [query]
    call pg_query
.out:
    ret

%macro RUN 2                        ; literal, nparams
    lea rdi, [%1]
    mov esi, %1_len
    mov edx, %2
    call run
%endmacro

; is_true(): eax = 1 when the first cell of the result is "t"
is_true:
    mov rax, [query + PGQ.first]
    test rax, rax
    jz .no
    mov rax, [rax + ROW_CELLS]
    test rax, rax
    jz .no
    cmp byte [rax], 't'
    jne .no
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; connect() -> rax: with cfg
connect:
    lea rdi, [db_conn]
    lea rsi, [cfg]
    jmp pg_connect

; create_database() -> 0 | -errno: connect to "postgres" and create cfg's one
create_database:
    push rbx
    push r12
    push r13
    mov r12, [cfg + DBCFG.name]
    mov r13, [cfg + DBCFG.name_len]
    mov rax, -EINVAL
    cmp r13, NAME_LIMIT
    ja .out

    lea rdi, [create]
    lea rsi, [s_create]
    mov edx, s_create_len
    call mem_copy
    xor ecx, ecx
.quote:                             ; an identifier: double every quote
    cmp rcx, r13
    jae .quoted
    mov dl, [r12 + rcx]
    mov [rax], dl
    inc rax
    inc rcx
    cmp dl, '"'
    jne .quote
    mov [rax], dl
    inc rax
    jmp .quote
.quoted:
    mov byte [rax], '"'
    inc rax
    lea rbx, [create]
    sub rax, rbx
    mov rbx, rax                    ; statement length

    lea rax, [s_maintenance]
    mov [cfg + DBCFG.name], rax
    mov qword [cfg + DBCFG.name_len], s_maintenance_len
    call connect
    mov [cfg + DBCFG.name], r12
    mov [cfg + DBCFG.name_len], r13
    test rax, rax
    jnz .out
    lea rdi, [db_conn]
    lea rsi, [create]
    mov rdx, rbx
    call pg_script
    test rax, rax
    jz .created
    ; somebody else created it in the meantime: 42P04 or 23505
    cmp dword [db_conn + PG.code], '42P0'
    jne .unique
    cmp byte [db_conn + PG.code + 4], '4'
    je .ignore
.unique:
    cmp dword [db_conn + PG.code], '2350'
    jne .out
    cmp byte [db_conn + PG.code + 4], '5'
    jne .out
.ignore:
    xor eax, eax
    jmp .close
.created:
    SAY 0, m_created
    call log_end
    xor eax, eax
.close:
    mov rbx, rax
    lea rdi, [db_conn]
    call pg_close
    mov rax, rbx
.out:
    pop r13
    pop r12
    pop rbx
    ret

; hash_of(r12 = migration): hex SHA-256 of the file into hexhash
hash_of:
    lea rdi, [sha256_desc]
    mov rsi, [r12 + MIG_sql]
    mov rdx, [r12 + MIG_sql + 8]
    lea rcx, [digest]
    call hash_oneshot
    lea rdi, [hexhash]
    lea rsi, [digest]
    mov edx, 32
    jmp hex_encode

; record(r12 = migration, rdi = insert statement, rsi = its length) -> rax
record:
    push rdi
    push rsi
    call hash_of
    PARAM_L 0, hexhash
    PARAM 1, [r12 + MIG_millis], [r12 + MIG_millis + 8]
    PARAM 2, [r12 + MIG_name], [r12 + MIG_name + 8]
    pop rsi
    pop rdi
    mov edx, 3
    jmp run

; apply(r12 = migration) -> 0 | -errno: each breakpoint-separated chunk
apply:
    push r13
    push r14
    push r15
    mov r13, [r12 + MIG_sql]        ; chunk start
    mov r14, r13
    add r14, [r12 + MIG_sql + 8]    ; end of file
.chunk:
    mov r15, r13                    ; search position
.search:
    lea rax, [r15 + breakpoint_len]
    cmp rax, r14
    ja .last
    mov rdi, r15
    mov esi, breakpoint_len
    lea rdx, [breakpoint]
    mov ecx, breakpoint_len
    call mem_eq
    test eax, eax
    jnz .split
    inc r15
    jmp .search
.split:
    lea rdi, [db_conn]
    mov rsi, r13
    mov rdx, r15
    sub rdx, r13
    call pg_script
    test rax, rax
    jnz .out
    lea r13, [r15 + breakpoint_len]
    jmp .chunk
.last:
    lea rdi, [db_conn]
    mov rsi, r13
    mov rdx, r14
    sub rdx, r13
    call pg_script
.out:
    pop r15
    pop r14
    pop r13
    ret

; adopt_prisma() -> 0 | -errno (logged)
adopt_prisma:
    push rbx
    push r12
    sub rsp, 8
    SCRIPT s_begin_snapshot
    test rax, rax
    jnz .error
    lea rdi, [prisma_check]
    mov rsi, [prisma_check_len]
    xor edx, edx
    call run
    test rax, rax
    jnz .error
    cmp qword [query + PGQ.nrows], 0
    jne .refuse
    SCRIPT s_table
    test rax, rax
    jnz .error
    SCRIPT s_columns
    test rax, rax
    jnz .error
    lea r12, [migrations]           ; the baseline
    lea rdi, [q_adopt]
    mov esi, q_adopt_len
    call record
    test rax, rax
    jnz .error
    SCRIPT s_commit
    test rax, rax
    jnz .error
    SAY 0, m_adopted
    call log_end
    xor eax, eax
    jmp .out
.refuse:
    mov rbx, [query + PGQ.first]
    SAY 2, m_prisma
    lea rdi, [k_problem]
    mov esi, k_problem_len
    mov rdx, [rbx + ROW_CELLS]
    mov rcx, [rbx + ROW_CELLS + 8]
    call log_kv
    call log_end
    mov rax, -EINVAL
    jmp .rollback
.error:
    mov rbx, rax
    lea rdi, [m_history]
    mov esi, m_history_len
    call db_log_error
    mov rax, rbx
.rollback:
    mov rbx, rax
    SCRIPT s_rollback
    mov rax, rbx
.out:
    add rsp, 8
    pop r12
    pop rbx
    ret

; db_migrate(cfg) -> 0 | -errno (logged). Leaves the connection closed.
FUNC db_migrate
    push rbx
    push r12
    push r13
    mov rsi, rdi
    lea rdi, [cfg]
    mov edx, DBCFG_size
    call mem_copy
    mov qword [cfg + DBCFG.timeout], LOCK_TIMEOUT
    mov qword [applied], 0

%macro OR_FAIL 1                    ; rax != 0: log %1 and leave
    lea r12, [%1]
    mov r13d, %1_len
    test rax, rax
    jnz .fail
%endmacro

    call connect
    test rax, rax
    jz .connected
    cmp dword [db_conn + PG.code], '3D00'
    jne .no_connect
    cmp byte [db_conn + PG.code + 4], '0'
    jne .no_connect
    call create_database
    OR_FAIL m_create
    call connect
.no_connect:
    OR_FAIL m_connect
.connected:
    PARAM_L 0, lock_name
    RUN q_lock, 1
    OR_FAIL m_lock

    PARAM_L 0, table_name
    RUN q_exists, 1
    OR_FAIL m_history
    call is_true
    test eax, eax
    jz .no_history
    RUN q_history, 0
    OR_FAIL m_history
    call is_true
    test eax, eax
    jnz .prepare
.no_history:
    PARAM_L 0, prisma_name
    RUN q_exists, 1
    OR_FAIL m_history
    call is_true
    test eax, eax
    jz .prepare
    call adopt_prisma
    test rax, rax
    jnz .close                      ; already logged

.prepare:
    SCRIPT s_table
    OR_FAIL m_history
    SCRIPT s_begin
    OR_FAIL m_history

    lea r12, [migrations]
.migration:
    lea rax, [migrations_end]
    cmp r12, rax
    jae .commit
    PARAM 0, [r12 + MIG_name], [r12 + MIG_name + 8]
    RUN q_applied, 1
    test rax, rax
    jnz .migration_failed
    cmp qword [query + PGQ.nrows], 0
    jne .next
    SAY 0, m_apply
    lea rdi, [k_name]
    mov esi, k_name_len
    mov rdx, [r12 + MIG_name]
    mov rcx, [r12 + MIG_name + 8]
    call log_kv
    call log_end
    call apply
    test rax, rax
    jnz .migration_failed
    lea rdi, [q_insert]
    mov esi, q_insert_len
    call record
    test rax, rax
    jnz .migration_failed
    inc qword [applied]
.next:
    add r12, MIG_size
    jmp .migration

.commit:
    SCRIPT s_commit
    OR_FAIL m_failed
    SAY 0, m_done
    lea rdi, [k_applied]
    mov esi, k_applied_len
    mov rdx, [applied]
    call log_kv_u64
    call log_end
    xor eax, eax
    jmp .close

.migration_failed:
    mov rbx, rax
    lea rdi, [m_failed]
    mov esi, m_failed_len
    call db_log_error               ; before ROLLBACK clears the details
    SCRIPT s_rollback
    mov rax, rbx
    jmp .close
.fail:
    mov rbx, rax
    mov rdi, r12
    mov rsi, r13
    call db_log_error
    mov rax, rbx
.close:
    mov rbx, rax
    lea rdi, [db_conn]
    call pg_close
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret
