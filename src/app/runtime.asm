; The settings upstream keeps in the "Zipline" table, with the same environment
; overrides (src/lib/config). Loaded once, before the workers fork.

%include "macros.inc"
%include "structs.inc"
%include "db.inc"
%include "app.inc"

extern arena_init, arena_alloc, json_parse, json_get, mem_copy, mem_eq
extern env_setting, parse_u64, parse_size, parse_duration, trim, make_cuid
extern db_arena_ready, db_exec, db_text, db_params, db_conn, pg_close
extern cfg_db_enabled
extern log_begin, log_msg, log_kv, log_end

%define T_BOOL  0
%define T_NUM   1
%define T_STR   2       ; dest: pointer, length
%define T_ARR   3       ; dest: array of (pointer, length), count
%define T_SIZE  4       ; "100mb" -> bytes
%define T_DUR   5       ; "1d" -> dest: milliseconds, pointer, length
%define T_ROUTE 6       ; dest: pointer, length; trimmed, lower case

struc ENT
    .col     resq 1
    .col_len resq 1
    .env     resq 1
    .env_len resq 1
    .type    resq 1
    .dest    resq 1
endstruc

; SET column, variable, type, destination
%macro SET 4
section .rodata
%%col: db %1
%%col_len equ $ - %%col
%%env: db %2
%%env_len equ $ - %%env
section .data
    dq %%col, %%col_len, %%env, %%env_len, %3, %4
%endmacro

; A string setting with its default.
%macro STR 2+
section .rodata
%%s: db %2, 0
%%len equ $ - %%s - 1
section .data
global st_%1
st_%1: dq %%s, %%len
%endmacro

%macro NUM 2
section .data
global st_%1
st_%1: dq %2
%endmacro

section .data
align 8
NUM return_https, 0
NUM files_length, 6
NUM assume_mimetypes, 0
NUM remove_gps, 0
NUM words_num, 3
NUM max_files, 1000
NUM extensionless, 0
NUM urls_length, 6
NUM robots, 1
NUM healthcheck, 1
NUM delete_max_views, 1
NUM max_file_size, 100 << 20
NUM pwa_enabled, 0
STR website_title, "Zipline"
STR theme_default, "system"
STR theme_dark, "builtin:dark_gray"
STR theme_light, "builtin:light_gray"
STR pwa_title, "Zipline"
STR pwa_short_name, "Zipline"
STR pwa_description, "Zipline"
STR pwa_theme_color, "#000000"
STR pwa_background_color, "#000000"
STR files_route, "/u"
STR urls_route, "/go"
STR default_format, "random"
STR date_format, "YYYY-MM-DD_HH:mm:ss"
STR words_sep, "-"
STR datasource_dir, "./uploads"
global st_default_domain, st_temp_dir, st_disabled_types, st_disabled_default
global st_disabled_ext, st_default_expiration, st_max_expiration, st_secret
st_default_domain:     dq 0, 0
st_temp_dir:           dq 0, 0
st_disabled_types:     dq 0, 0
st_disabled_default:   dq 0, 0
st_disabled_ext:       dq 0, 0
st_default_expiration: dq 0, 0, 0
st_max_expiration:     dq 0, 0, 0
st_secret:             dq 0, 0

table:
    SET "coreReturnHttpsUrls", "CORE_RETURN_HTTPS_URLS", T_BOOL, st_return_https
    SET "coreDefaultDomain", "CORE_DEFAULT_DOMAIN", T_STR, st_default_domain
    SET "coreTempDirectory", "CORE_TEMP_DIRECTORY", T_STR, st_temp_dir
    SET "filesRoute", "FILES_ROUTE", T_ROUTE, st_files_route
    SET "filesLength", "FILES_LENGTH", T_NUM, st_files_length
    SET "filesDefaultFormat", "FILES_DEFAULT_FORMAT", T_STR, st_default_format
    SET "filesDisabledTypes", "FILES_DISABLED_TYPES", T_ARR, st_disabled_types
    SET "filesDisabledTypesDefault", "FILES_DISABLED_TYPES_DEFAULT", T_STR, st_disabled_default
    SET "filesDisabledExtensions", "FILES_DISABLED_EXTENSIONS", T_ARR, st_disabled_ext
    SET "filesMaxFileSize", "FILES_MAX_FILE_SIZE", T_SIZE, st_max_file_size
    SET "filesDefaultExpiration", "FILES_DEFAULT_EXPIRATION", T_DUR, st_default_expiration
    SET "filesMaxExpiration", "FILES_MAX_EXPIRATION", T_DUR, st_max_expiration
    SET "filesAssumeMimetypes", "FILES_ASSUME_MIMETYPES", T_BOOL, st_assume_mimetypes
    SET "filesDefaultDateFormat", "FILES_DEFAULT_DATE_FORMAT", T_STR, st_date_format
    SET "filesRemoveGpsMetadata", "FILES_REMOVE_GPS_METADATA", T_BOOL, st_remove_gps
    SET "filesRandomWordsNumAdjectives", "FILES_RANDOM_WORDS_NUM_ADJECTIVES", T_NUM, st_words_num
    SET "filesRandomWordsSeparator", "FILES_RANDOM_WORDS_SEPARATOR", T_STR, st_words_sep
    SET "filesMaxFilesPerUpload", "FILES_MAX_FILES_PER_UPLOAD", T_NUM, st_max_files
    SET "filesExtensionlessUrls", "FILES_EXTENSIONLESS_URLS", T_BOOL, st_extensionless
    SET "urlsRoute", "URLS_ROUTE", T_ROUTE, st_urls_route
    SET "urlsLength", "URLS_LENGTH", T_NUM, st_urls_length
    SET "featuresRobotsTxt", "FEATURES_ROBOTS_TXT", T_BOOL, st_robots
    SET "featuresHealthcheck", "FEATURES_HEALTHCHECK", T_BOOL, st_healthcheck
    SET "featuresDeleteOnMaxViews", "FEATURES_DELETE_ON_MAX_VIEWS", T_BOOL, st_delete_max_views
    SET "websiteTitle", "WEBSITE_TITLE", T_STR, st_website_title
    SET "websiteThemeDefault", "WEBSITE_THEME_DEFAULT", T_STR, st_theme_default
    SET "websiteThemeDark", "WEBSITE_THEME_DARK", T_STR, st_theme_dark
    SET "websiteThemeLight", "WEBSITE_THEME_LIGHT", T_STR, st_theme_light
    SET "pwaEnabled", "PWA_ENABLED", T_BOOL, st_pwa_enabled
    SET "pwaTitle", "PWA_TITLE", T_STR, st_pwa_title
    SET "pwaShortName", "PWA_SHORT_NAME", T_STR, st_pwa_short_name
    SET "pwaDescription", "PWA_DESCRIPTION", T_STR, st_pwa_description
    SET "pwaThemeColor", "PWA_THEME_COLOR", T_STR, st_pwa_theme_color
    SET "pwaBackgroundColor", "PWA_BACKGROUND_COLOR", T_STR, st_pwa_background_color
table_end:

section .rodata
LSTR log_name, "config"
LSTR k_variable, "variable"
LSTR n_secret, "CORE_SECRET"
LSTR n_type, "DATASOURCE_TYPE"
LSTR n_directory, "DATASOURCE_LOCAL_DIRECTORY"
LSTR n_local, "local"
LSTR n_changethis, "changethis"
LSTR t_true, "true"
LSTR t_false, "false"
LSTR t_temp_suffix, "/uploads/.tmp"
LSTR msg_secret, "CORE_SECRET must be set, at least 32 characters long and not 'changethis'"
LSTR msg_s3, "DATASOURCE_TYPE: only 'local' is supported so far"
LSTR msg_ignored, "ignoring invalid value"
LSTR msg_routes, "filesRoute and urlsRoute cannot match unless both are /"
LSTR msg_gps, "filesRemoveGpsMetadata is on but GPS removal is not implemented yet: uploads keep their metadata"
LSTR msg_load, "could not read the settings from the database"
SQL sql_ensure, `INSERT INTO "Zipline" ("id", "updatedAt", "coreTempDirectory") SELECT $1, now(), $2 WHERE NOT EXISTS (SELECT 1 FROM "Zipline")`
SQL sql_row, `SELECT row_to_json(z)::text FROM "Zipline" z LIMIT 1`

section .bss align=16
arena:   resb ARENA_size
cwd:     resb 4096 + 32
new_id:  resb 24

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

; ignored(name, len)
ignored:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov edi, 1
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_ignored]
    mov esi, msg_ignored_len
    call log_msg
    lea rdi, [k_variable]
    mov esi, k_variable_len
    mov rdx, rbx
    mov rcx, r12
    call log_kv
    call log_end
    add rsp, 8
    pop r12
    pop rbx
    ret

; alloc(size) -> pointer in the settings arena (traps when it is full)
alloc:
    mov rsi, rdi
    lea rdi, [arena]
    call arena_alloc
    test rax, rax
    js .full
    ret
.full:
    ud2

; keep(ptr, len) -> rax = a NUL-terminated copy, rdx = len
keep:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    lea rdi, [rsi + 1]
    call alloc
    push rax
    mov rdi, rax
    mov rsi, rbx
    mov rdx, r12
    call mem_copy
    mov byte [rax], 0
    pop rax
    mov rdx, r12
    add rsp, 8
    pop r12
    pop rbx
    ret

; apply_text(r15 = entry, rbx = text, r12 = length) -> rax = 1 when accepted
; For STR, SIZE, DUR and ROUTE.
apply_text:
    push r13
    push r14
    sub rsp, 8
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    cmp rax, T_STR
    je .string
    cmp rax, T_ROUTE
    je .route
    cmp rax, T_SIZE
    je .size
    mov rdi, rbx                    ; duration
    mov rsi, r12
    call parse_duration
    test rax, rax
    jle .bad
    mov [r13], rax
    mov rdi, rbx
    mov rsi, r12
    call keep
    mov [r13 + 8], rax
    mov [r13 + 16], rdx
    jmp .ok
.size:
    mov rdi, rbx
    mov rsi, r12
    call parse_size
    test rax, rax
    js .bad
    mov [r13], rax
    jmp .ok
.route:
    mov rdi, rbx
    mov rsi, r12
    call trim
    test rdx, rdx
    jz .bad
    cmp byte [rax], '/'
    jne .bad
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov [r13], rax
    mov [r13 + 8], rdx
    xor ecx, ecx
.lower:
    cmp rcx, rdx
    jae .ok
    movzx esi, byte [rax + rcx]
    sub esi, 'A'
    cmp esi, 25
    ja .next_letter
    or byte [rax + rcx], 32
.next_letter:
    inc rcx
    jmp .lower
.string:
    mov rdi, rbx
    mov rsi, r12
    call keep
    mov [r13], rax
    mov [r13 + 8], rdx
.ok:
    mov eax, 1
    jmp .out
.bad:
    xor eax, eax
.out:
    add rsp, 8
    pop r14
    pop r13
    ret

; from_column(r15 = entry, rbx = JSON node)
from_column:
    push r12
    push r13
    push r14
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    mov rcx, [rbx + JSON.type]
    cmp rax, T_BOOL
    je .bool
    cmp rax, T_NUM
    je .number
    cmp rax, T_ARR
    je .array
    cmp rcx, J_STRING
    jne .out                        ; NULL keeps the default
    mov r12, [rbx + JSON.len]
    mov rbx, [rbx + JSON.ptr]
    call apply_text
    test eax, eax
    jnz .out
    jmp .invalid
.bool:
    cmp rcx, J_TRUE
    je .true
    cmp rcx, J_FALSE
    jne .out
    mov qword [r13], 0
    jmp .out
.true:
    mov qword [r13], 1
    jmp .out
.number:
    cmp rcx, J_NUMBER
    jne .out
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    call parse_u64
    test rax, rax
    js .invalid
    mov [r13], rax
    jmp .out
.array:
    cmp rcx, J_ARRAY
    jne .out
    mov r14, [rbx + JSON.len]       ; element count
    mov rdi, r14
    shl rdi, 4
    add rdi, 16
    call alloc
    mov r12, rax
    mov [r13], rax
    mov qword [r13 + 8], 0
    mov rbx, [rbx + JSON.child]
.element:
    test rbx, rbx
    jz .out
    cmp qword [rbx + JSON.type], J_STRING
    jne .next_element
    mov rdi, [rbx + JSON.ptr]
    mov rsi, [rbx + JSON.len]
    call keep
    mov rcx, [r13 + 8]
    shl rcx, 4
    mov [r12 + rcx], rax
    mov [r12 + rcx + 8], rdx
    inc qword [r13 + 8]
.next_element:
    mov rbx, [rbx + JSON.next]
    jmp .element
.invalid:
    mov rdi, [r15 + ENT.col]
    mov rsi, [r15 + ENT.col_len]
    call ignored
.out:
    pop r14
    pop r13
    pop r12
    ret

; from_env(r15 = entry)
from_env:
    push rbx
    push r12
    push r13
    push r14
    sub rsp, 8
    mov rdi, [r15 + ENT.env]
    mov rsi, [r15 + ENT.env_len]
    call env_setting
    test rax, rax
    jz .out
    mov rbx, rax
    mov r12, rdx
    mov r13, [r15 + ENT.dest]
    mov rax, [r15 + ENT.type]
    cmp rax, T_BOOL
    je .bool
    cmp rax, T_NUM
    je .number
    cmp rax, T_ARR
    je .array
    call apply_text
    test eax, eax
    jnz .out
    jmp .invalid
.bool:
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [t_true]
    mov ecx, t_true_len
    call mem_eq
    test eax, eax
    jnz .true
    mov rdi, rbx
    mov rsi, r12
    lea rdx, [t_false]
    mov ecx, t_false_len
    call mem_eq
    test eax, eax
    jz .invalid
    mov qword [r13], 0
    jmp .out
.true:
    mov qword [r13], 1
    jmp .out
.number:
    mov rdi, rbx
    mov rsi, r12
    call parse_u64
    test rax, rax
    js .invalid
    mov [r13], rax
    jmp .out
.array:
    ; comma separated; empty items are dropped, the rest trimmed
    lea rdi, [r12 * 8 + 32]
    shl rdi, 1
    call alloc
    mov r14, rax
    mov [r13], rax
    mov qword [r13 + 8], 0
    add r12, rbx                    ; end
.item:
    cmp rbx, r12
    jae .out
    mov rax, rbx
.scan:
    cmp rax, r12
    jae .scanned
    cmp byte [rax], ','
    je .scanned
    inc rax
    jmp .scan
.scanned:
    mov rdi, rbx
    mov rsi, rax
    sub rsi, rbx
    lea rbx, [rax + 1]
    test rsi, rsi
    jz .item
    call trim
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov rcx, [r13 + 8]
    shl rcx, 4
    mov [r14 + rcx], rax
    mov [r14 + rcx + 8], rdx
    inc qword [r13 + 8]
    jmp .item
.invalid:
    mov rdi, [r15 + ENT.env]
    mov rsi, [r15 + ENT.env_len]
    call ignored
.out:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; resolve_temp_dir(): an absolute path, by default ./uploads/.tmp
resolve_temp_dir:
    push rbx
    push r12
    sub rsp, 8
    lea rdi, [cwd]
    mov esi, 4096
    SYSCALL SYS_getcwd
    test rax, rax
    js .out
    lea rbx, [rax - 1]              ; length without the NUL
    mov r12, [st_temp_dir + 8]
    test r12, r12
    jnz .given
    lea rdi, [cwd]
    add rdi, rbx
    lea rsi, [t_temp_suffix]
    mov edx, t_temp_suffix_len
    call mem_copy
    lea rdi, [cwd]
    lea rsi, [rbx + t_temp_suffix_len]
    call keep
    mov [st_temp_dir], rax
    mov [st_temp_dir + 8], rdx
.out:
.given:
    add rsp, 8
    pop r12
    pop rbx
    ret

; load_row() -> 0 | -errno: the settings row, created on first start
load_row:
    push rbx
    push r12
    push r15
    call db_arena_ready
    test rax, rax
    js .out
    lea rdi, [new_id]
    call make_cuid
    lea rax, [new_id]
    DBP 0, rax, 24
    DBP 1, [st_temp_dir], [st_temp_dir + 8]
    DBCALL db_exec, sql_ensure, 2
    test rax, rax
    jnz .out
    DBCALL db_text, sql_row, 0
    test rax, rax
    js .out
    mov rsi, -EINVAL
    test rax, rax
    jz .fail
    mov rsi, rax
    lea rdi, [arena]
    call json_parse
    test rax, rax
    js .out
    mov r12, rax                    ; the row
    lea r15, [table]
.column:
    lea rax, [table_end]
    cmp r15, rax
    jae .done
    mov rdi, r12
    mov rsi, [r15 + ENT.col]
    mov rdx, [r15 + ENT.col_len]
    call json_get
    test rax, rax
    jz .next
    mov rbx, rax
    call from_column
.next:
    add r15, ENT_size
    jmp .column
.done:
    xor eax, eax
    jmp .out
.fail:
    mov rax, rsi
.out:
    pop r15
    pop r12
    pop rbx
    ret

; runtime_load() -> 0 | -1 (logged)
; Leaves the database connection closed, ready for the workers to fork.
FUNC runtime_load
    push rbx
    push r12
    push r15
    lea rdi, [arena]
    mov esi, 1 << 20
    call arena_init
    test rax, rax
    js .fail

    lea rdi, [n_secret]
    mov esi, n_secret_len
    call env_setting
    mov [st_secret], rax
    mov [st_secret + 8], rdx
    cmp qword [cfg_db_enabled], 0
    je .secret_ok                   ; test mode: nothing to protect
    cmp rdx, 32
    jb .bad_secret
.secret_ok:

    lea rdi, [n_type]
    mov esi, n_type_len
    call env_setting
    test rax, rax
    jz .directory
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [n_local]
    mov ecx, n_local_len
    call mem_eq
    test eax, eax
    jz .bad_type
.directory:
    lea rdi, [n_directory]
    mov esi, n_directory_len
    call env_setting
    test rax, rax
    jz .settings
    test rdx, rdx
    jz .settings
    mov rdi, rax
    mov rsi, rdx
    call keep
    mov [st_datasource_dir], rax
    mov [st_datasource_dir + 8], rdx

.settings:
    cmp qword [cfg_db_enabled], 0
    je .environment
    call resolve_temp_dir           ; the value a new row is created with
    call load_row
    test rax, rax
    js .load_failed
.environment:
    lea r15, [table]
.variable:
    lea rax, [table_end]
    cmp r15, rax
    jae .checks
    call from_env
    add r15, ENT_size
    jmp .variable
.checks:
    call resolve_temp_dir
    ; the two public routes must differ unless both are the root
    mov rdi, [st_files_route]
    mov rsi, [st_files_route + 8]
    mov rdx, [st_urls_route]
    mov rcx, [st_urls_route + 8]
    call mem_eq
    test eax, eax
    jz .routes_ok
    cmp qword [st_files_route + 8], 1
    jne .bad_routes
.routes_ok:
    cmp qword [st_remove_gps], 0
    je .close
    mov edi, 1
    lea rsi, [msg_gps]
    mov edx, msg_gps_len
    call say
.close:
    cmp qword [cfg_db_enabled], 0
    je .ok
    lea rdi, [db_conn]
    call pg_close
.ok:
    xor eax, eax
    jmp .out
.bad_secret:
    lea rsi, [msg_secret]
    mov edx, msg_secret_len
    jmp .report
.bad_type:
    lea rsi, [msg_s3]
    mov edx, msg_s3_len
    jmp .report
.bad_routes:
    lea rsi, [msg_routes]
    mov edx, msg_routes_len
    jmp .report
.load_failed:
    lea rsi, [msg_load]
    mov edx, msg_load_len
.report:
    mov edi, 2
    call say
.fail:
    mov rax, -1
.out:
    pop r15
    pop r12
    pop rbx
    ret
