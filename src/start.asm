; Process entry point: no libc, so the kernel's stack layout is read directly.

%include "macros.inc"

extern partial_init, ctl_main, mem_eq, write_all
extern env_init, env_setting, log_init, config_load, server_run
extern db_settings, db_migrate, cfg_db, runtime_load, naming_init, files_init
extern shared_init, on_reload
extern st_assume_mimetypes, st_datasource_dir, st_temp_dir, i18n_init, theme_init, tasks_register, ratelimit_init, mfa_init
extern ds_s3, ds_check
extern log_begin, log_msg, log_kv, log_end

section .rodata
LSTR log_name, "server"
LSTR msg_no_database, "no database configured: set DATABASE_URL, or DATABASE_HOST and the other DATABASE_ variables"
LSTR msg_mkdir, "could not create a directory"
LSTR msg_memory, "could not allocate memory"
LSTR k_path, "path"
LSTR n_no_database, "ZIPLINE_NO_DATABASE"    ; for the tests of the HTTP layer
LSTR v_one, "1"
LSTR n_openapi, "ZIPLINE_OUTPUT_OPENAPI"
LSTR v_true, "true"
LSTR msg_openapi, "OpenAPI schema written to openapi.json"
LSTR msg_openapi_failed, "could not write openapi.json"
openapi_path: db "openapi.json", 0
; upstream's document for the routes this server has (scripts/openapi.py)
openapi: incbin "assets/openapi.json"
openapi_len equ $ - openapi

section .bss
path: resb 4097
stack: resq 1                   ; argc, then argv

section .text

; fail(msg, len)
fail:
    push rbx
    push r12
    sub rsp, 8
    mov rbx, rdi
    mov r12, rsi
    mov edi, 2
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

; make_dirs(ptr, len) -> 0 | -errno: the directory and its missing parents
make_dirs:
    push rbx
    push r12
    push r13
    mov r13, rsi
    test rsi, rsi
    jz .invalid
    cmp rsi, 4096
    ja .invalid
    mov rcx, rsi
    lea rdx, [path]
    mov r8, rdi
.copy:
    mov al, [r8 + rcx - 1]
    mov [rdx + rcx - 1], al
    dec rcx
    jnz .copy
    mov byte [rdx + rsi], 0
    mov ebx, 1                      ; never cut at the leading '/'
.next:
    cmp rbx, r13
    ja .done
    lea r12, [path]
    mov al, [r12 + rbx]
    cmp al, '/'
    je .cut
    test al, al
    jnz .step
.cut:
    mov byte [r12 + rbx], 0
    mov edi, AT_FDCWD
    mov rsi, r12
    mov edx, 0o755
    SYSCALL SYS_mkdirat
    cmp rbx, r13
    je .last
    mov byte [r12 + rbx], '/'
    jmp .step
.last:
    test rax, rax
    jz .done
    cmp rax, -EEXIST
    jne .out
    jmp .done
.step:
    inc rbx
    jmp .next
.invalid:
    mov rax, -EINVAL
    jmp .out
.done:
    xor eax, eax
.out:
    pop r13
    pop r12
    pop rbx
    ret

; what settings read again after a change may need
after_reload:
    sub rsp, 8
    call naming_init
    lea rdi, [st_temp_dir]
    call ensure_dir
    add rsp, 8
    ret

; write_openapi() -> 0 | -errno: ./openapi.json
write_openapi:
    push rbx
    mov edi, AT_FDCWD
    lea rsi, [openapi_path]
    mov edx, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC
    mov r10d, 0o644
    SYSCALL SYS_openat
    test rax, rax
    js .out
    mov rbx, rax
    mov rdi, rax
    lea rsi, [openapi]
    mov edx, openapi_len
    call write_all
    push rax
    mov rdi, rbx
    SYSCALL SYS_close
    pop rax
.out:
    pop rbx
    ret

; asked_for_ctl() -> ZF clear when the first argument is "ctl"
asked_for_ctl:
    sub rsp, 8
    mov rax, [stack]
    cmp qword [rax], 2
    jb .no
    mov rdi, [rax + 16]
    cmp dword [rdi], 'ctl'          ; with its NUL
    jne .no
    or eax, 1
    jmp .out
.no:
    xor eax, eax
.out:
    lea rsp, [rsp + 8]              ; "add" would replace the flags
    ret

; ensure_dir(setting) -> 0 | -errno (logged)
ensure_dir:
    push rbx
    mov rbx, rdi
    mov rdi, [rbx]
    mov rsi, [rbx + 8]
    call make_dirs
    test rax, rax
    jz .out
    mov edi, 2
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_mkdir]
    mov esi, msg_mkdir_len
    call log_msg
    lea rdi, [k_path]
    mov esi, k_path_len
    mov rdx, [rbx]
    mov rcx, [rbx + 8]
    call log_kv
    call log_end
    mov rax, -EIO
.out:
    pop rbx
    ret

global _start:function
_start:
    xor ebp, ebp
    mov [stack], rsp
    mov rax, [rsp]                  ; argc
    lea rdi, [rsp + rax * 8 + 16]   ; envp
    and rsp, -16
    call env_init
    call log_init
    lea rdi, [n_openapi]
    mov esi, n_openapi_len
    call env_setting
    test rax, rax
    jz .serve
    mov rdi, rax
    mov rsi, rdx
    lea rdx, [v_true]
    mov ecx, v_true_len
    call mem_eq
    test eax, eax
    jnz .openapi
.serve:
    call config_load
    test rax, rax
    js .failed
    call db_settings
    test rax, rax
    js .failed
    jz .no_database
    call asked_for_ctl
    jnz .ctl                        ; it leaves the schema as it is
    lea rdi, [cfg_db]
    call db_migrate                 ; before listening, as upstream
    test rax, rax
    js .failed
    jmp .settings
.no_database:
    lea rdi, [n_no_database]
    mov esi, n_no_database_len
    call env_setting
    test rax, rax
    jz .missing
    cmp rdx, v_one_len
    jne .missing
    cmp byte [rax], '1'
    jne .missing
.settings:
    call runtime_load
    test rax, rax
    js .failed
    cmp qword [ds_s3], 0
    jne .temporary
    lea rdi, [st_datasource_dir]
    call ensure_dir
    test rax, rax
    js .failed
.temporary:
    lea rdi, [st_temp_dir]
    call ensure_dir
    test rax, rax
    js .failed
    ; as upstream, a bucket that cannot be used stops the server at once
    cmp qword [ds_s3], 0
    je .storage
    call ds_check
    test rax, rax
    jnz .failed
.storage:
    call naming_init
    call files_init
    test rax, rax
    js .no_memory
    call i18n_init
    test rax, rax
    js .no_memory
    call theme_init
    test rax, rax
    js .no_memory
    call shared_init
    test rax, rax
    js .no_memory
    call ratelimit_init
    test rax, rax
    js .no_memory
    call mfa_init
    test rax, rax
    js .no_memory
    call partial_init
    test rax, rax
    js .no_memory
    lea rax, [after_reload]
    mov [on_reload], rax
    call tasks_register
    call server_run
    mov edi, eax
.exit:
    SYSCALL SYS_exit_group
.openapi:
    call write_openapi
    test rax, rax
    jnz .openapi_failed
    xor edi, edi
    lea rsi, [log_name]
    mov edx, log_name_len
    call log_begin
    lea rdi, [msg_openapi]
    mov esi, msg_openapi_len
    call log_msg
    call log_end
    xor edi, edi
    jmp .exit
.openapi_failed:
    lea rdi, [msg_openapi_failed]
    mov esi, msg_openapi_failed_len
    call fail
    jmp .failed
.ctl:
    call runtime_load
    test rax, rax
    js .failed
    mov qword [st_assume_mimetypes], 1     ; import-dir needs the type tables
    call naming_init
    call files_init
    test rax, rax
    js .no_memory
    mov rax, [stack]
    mov rdi, [rax]
    lea rsi, [rax + 8]
    call ctl_main
    mov edi, eax
    jmp .exit
.missing:
    lea rdi, [msg_no_database]
    mov esi, msg_no_database_len
    call fail
    jmp .failed
.no_memory:
    lea rdi, [msg_memory]
    mov esi, msg_memory_len
    call fail
.failed:
    mov edi, 1
    jmp .exit
